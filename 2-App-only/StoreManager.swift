//  StoreManager.swift
//  Zero-dependency StoreKit 2: products, purchase, Transaction.updates, entitlements, restore.
//  Target membership: App only.

import StoreKit
import WidgetKit
import Observation

enum PurchaseOutcome {
    case success, cancelled, pending, failed(String)
}

enum RestoreOutcome {
    case restored, expired, noActivePurchase, nothingToRestore, failed(String)

    var message: String {
        switch self {
        case .restored: "Welcome back! Blobo Pro has been restored."
        case .expired: "Your previous Blobo Pro subscription has expired."
        case .noActivePurchase: "We found a previous purchase, but it no longer grants Blobo Pro."
        case .nothingToRestore: "We couldn't find any previous purchases for this Apple ID."
        case .failed(let m): "Restore failed: \(m)"
        }
    }
}

@Observable
@MainActor
final class StoreManager {
    enum LoadState { case idle, loading, loaded, failed(String) }

    private(set) var products: [Product] = []
    private(set) var loadState: LoadState = .idle
    private(set) var storeActionInProgress = false
    var loadStateIsUnavailable: Bool {
        if case .loaded = loadState { return false }
        return true
    }
    var isPro: Bool { verifiedUntil.map { Date.now < $0 } ?? false }
    private var verifiedUntil: Date?
    private(set) var activeProductID: String?
    private(set) var expirationDate: Date?
    private(set) var willAutoRenew: Bool?
    private(set) var trialEligibleIDs: Set<String> = []

    @ObservationIgnored private var access = LocalPurchaseAccess()
    @ObservationIgnored private var account: AuthAccount?
    @ObservationIgnored private var accountGeneration = UUID()
    @ObservationIgnored private var coverageRead = UUID()
    @ObservationIgnored private var hasPublishedAccess = false
    @ObservationIgnored var reportCloudError: ((Error) -> Void)?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private var entitlementRead = UUID()
    @ObservationIgnored private var productRequest = UUID()
    @ObservationIgnored private var updatesTask: Task<Void, Never>?

    deinit { updatesTask?.cancel(); expiryTask?.cancel() }

    // MARK: Lifecycle

    func setPurchaseAccount(_ account: AuthAccount?, allowsDeviceOnlyPurchases: Bool) {
        guard !hasPublishedAccess || account?.cloudID != self.account?.cloudID
            || account?.signedInAt != self.account?.signedInAt
            || allowsDeviceOnlyPurchases != access.allowsDeviceOnlyPurchases else { return }
        self.account = account
        accountGeneration = UUID()
        entitlementRead = UUID()
        expiryTask?.cancel()
        verifiedUntil = nil
        activeProductID = nil
        expirationDate = nil
        willAutoRenew = nil
        let cached = hasPublishedAccess ? nil : LocalPurchaseAccess.read()
        access = LocalPurchaseAccess(accountID: account?.cloudID, allowsDeviceOnlyPurchases: allowsDeviceOnlyPurchases)
        if let id = account?.cloudID, cached?.accountID == id {
            access.coverage = cached?.coverage ?? []
        }
        access.publish()
        hasPublishedAccess = true
        WidgetRefresh.request()
    }

    /// Call once at launch. Listening starts first so no transaction is missed.
    func start() async {
        guard updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                guard let self else { return }
                if case .verified(let transaction) = result {
                    await transaction.finish()
                    await self.refreshEntitlements()
                    await self.syncCloudPurchase(result)
                }
            }
        }
        async let catalog: Void = loadProducts()
        await refreshEntitlements()
        await catalog
    }

    func loadProducts() async {
        if case .loading = loadState { return }
        loadState = .loading
        products = []
        trialEligibleIDs = []
        let request = UUID()
        productRequest = request
        let timeout = Task {
            try await Task.sleep(for: .seconds(15))
            guard productRequest == request else { return }
            productRequest = UUID()
            loadState = .failed("The App Store didn’t respond. Try again in a moment.")
        }
        defer { timeout.cancel() }
        do {
            let fetched = try await Product.products(for: ProProduct.allCases.map(\.rawValue))
            let available = ProProduct.allCases.compactMap { kind in
                fetched.first { product in
                    product.id == kind.rawValue &&
                        product.type == (kind == .lifetime ? .nonConsumable : .autoRenewable)
                }
            }
            var eligible: Set<String> = []
            for product in available {
                if let subscription = product.subscription, await subscription.isEligibleForIntroOffer {
                    eligible.insert(product.id)
                }
            }
            guard request == productRequest else { return }
            products = available
            trialEligibleIDs = eligible
            loadState = available.isEmpty ? .failed("Plans aren't available right now.") : .loaded
            timeout.cancel()
            // Entitlements can arrive before the catalog, leaving no subscription to query.
            if let activeProductID, willAutoRenew == nil,
               available.contains(where: { $0.id == activeProductID && $0.subscription != nil }) {
                await refreshEntitlements()
            }
        } catch {
            guard request == productRequest else { return }
            loadState = .failed("Plans couldn’t be loaded. Check your connection and try again.")
        }
    }

    // MARK: Purchase / Restore

    func purchase(_ product: Product) async -> PurchaseOutcome {
        guard !storeActionInProgress else { return .failed("A purchase or restore is already in progress.") }
        guard !loadStateIsUnavailable, products.contains(where: { $0.id == product.id }) else {
            return .failed("This plan is temporarily unavailable.")
        }
        storeActionInProgress = true
        defer { storeActionInProgress = false }
        let accountToken = access.accountID
        guard accountToken != nil || access.allowsDeviceOnlyPurchases else {
            return .failed("Sign in to your Blobo account to purchase Pro.")
        }
        let generation = accountGeneration
        do {
            let options: Set<Product.PurchaseOption> = accountToken.map { [.appAccountToken($0)] } ?? []
            switch try await product.purchase(options: options) {
            case .success(let proof):
                if case .verified(let transaction) = proof {
                    await transaction.finish()
                    guard generation == accountGeneration else { throw BackendError.accountMismatch }
                    if let account {
                        try await reconcilePurchases(userID: account.userID, proof: proof)
                    } else {
                        await refreshEntitlements()
                    }
                    guard generation == accountGeneration else { throw BackendError.accountMismatch }
                    return isPro ? .success : .failed("Your purchase is complete. Try Restore Purchases to verify Pro.")
                }
                if case .unverified(_, let error) = proof { return .failed(error.localizedDescription) }
                return .failed("The purchase could not be verified.")
            case .userCancelled:
                return .cancelled
            case .pending:
                return .pending
            @unknown default:
                return .failed("Unknown purchase result.")
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Required by App Store Review Guideline 3.1.1: shown on the paywall AND in Settings.
    func restore() async -> RestoreOutcome {
        guard !storeActionInProgress else { return .failed("A purchase or restore is already in progress.") }
        storeActionInProgress = true
        defer { storeActionInProgress = false }
        do {
            let generation = accountGeneration
            guard access.accountID != nil || access.allowsDeviceOnlyPurchases else {
                return .failed("Sign in to your Blobo account to restore Pro.")
            }
            try await AppStore.sync()
            guard generation == accountGeneration else { throw BackendError.accountMismatch }
            if let account {
                try await reconcilePurchases(userID: account.userID)
            } else {
                await refreshEntitlements()
            }
            guard generation == accountGeneration else { throw BackendError.accountMismatch }
            if isPro { return .restored }
            var foundPurchase = false
            for product in ProProduct.allCases {
                guard generation == accountGeneration else { throw BackendError.accountMismatch }
                if case .verified(let transaction)? = await Transaction.latest(for: product.rawValue) {
                    guard generation == accountGeneration else { throw BackendError.accountMismatch }
                    foundPurchase = true
                    if access.validUntil(for: transaction) != nil,
                       let expiry = transaction.expirationDate, expiry <= .now {
                        return .expired
                    }
                }
            }
            return foundPurchase ? .noActivePurchase : .nothingToRestore
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: Entitlements

    func refreshEntitlements() async {
        let read = UUID()
        entitlementRead = read
        let scope = access
        var best: Transaction?
        var activeUntil: Date?
        if scope.allowsDeviceOnlyPurchases || !scope.coverage.isEmpty {
            for await result in Transaction.currentEntitlements {
                guard case .verified(let transaction) = result, let end = scope.validUntil(for: transaction),
                      end > .now, end > (activeUntil ?? .distantPast) else { continue }
                best = transaction
                activeUntil = end
            }
        }
        guard entitlementRead == read else { return }

        let changed = verifiedUntil != activeUntil
        activeProductID = best?.productID
        willAutoRenew = nil
        expirationDate = activeUntil == .distantFuture ? nil : activeUntil
        verifiedUntil = activeUntil
        if changed { WidgetRefresh.request() }
        expiryTask?.cancel()
        if let end = expirationDate {
            expiryTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
                    await self?.refreshEntitlements()
                } catch {}
            }
        }

        let renewal = await verifiedRenewal(for: best)
        if entitlementRead == read { willAutoRenew = renewal }
    }

    private func verifiedRenewal(for transaction: Transaction?) async -> Bool? {
        guard let transaction,
              let subscription = products.first(where: { $0.id == transaction.productID })?.subscription,
              let statuses = try? await subscription.status else { return nil }
        for status in statuses {
            if case .verified(let current) = status.transaction, current.id == transaction.id,
               case .verified(let renewal) = status.renewalInfo {
                return renewal.willAutoRenew
            }
        }
        return nil
    }

    private func syncCloudPurchase(_ proof: VerificationResult<Transaction>? = nil) async {
        guard let account else { return }
        let generation = accountGeneration
        do {
            try await reconcilePurchases(userID: account.userID, proof: proof)
        } catch {
            if accountGeneration == generation { reportCloudError?(error) }
        }
    }

    /// Submit verified proofs even when expired or revoked so Apple history can close stale coverage.
    func reconcilePurchases(userID: String, proof: VerificationResult<Transaction>? = nil) async throws {
        guard BackendConfig.isConfigured, let accountID = access.accountID,
              accountID == UUID(uuidString: userID) else { return }
        let generation = accountGeneration
        var results: [VerificationResult<Transaction>] = []
        if let proof {
            results = [proof]
        } else {
            for product in ProProduct.allCases {
                if let latest = await Transaction.latest(for: product.rawValue) { results.append(latest) }
            }
        }

        var firstError: Error?
        var lineages = Set<UInt64>()
        for result in results {
            try Task.checkCancellation()
            guard accountGeneration == generation else { return }
            guard case .verified(let transaction) = result,
                  transaction.ownershipType == .purchased,
                  ProProduct(rawValue: transaction.productID) != nil,
                  transaction.appAccountToken == nil || transaction.appAccountToken == accountID,
                  lineages.insert(transaction.originalID).inserted else { continue }
            do {
                try await SupabaseClient.$expectedUserID.withValue(accountID) {
                    try await SupabaseClient.shared.invoke("reconcile-app-store", [
                        "signedTransaction": result.jwsRepresentation,
                        "userId": accountID.uuidString.lowercased(),
                    ])
                }
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        try Task.checkCancellation()
        guard accountGeneration == generation else { return }
        let read = UUID()
        coverageRead = read
        let coverage: [LocalPurchaseAccess.Coverage]
        do {
            coverage = try await SupabaseClient.$expectedUserID.withValue(accountID) {
                try await SupabaseClient.shared.rpc("current_purchase_coverage")
            }
        } catch BackendError.notSignedIn {
            if accountGeneration == generation && coverageRead == read {
                await applyCoverage([])
            }
            throw BackendError.notSignedIn
        }
        try Task.checkCancellation()
        guard accountGeneration == generation, coverageRead == read else { return }
        await applyCoverage(coverage)
        if let firstError { throw firstError }
    }

    private func applyCoverage(_ coverage: [LocalPurchaseAccess.Coverage]) async {
        if access.coverage != coverage {
            access.coverage = coverage
            access.publish()
            WidgetRefresh.request()
        }
        await refreshEntitlements()
    }

    // MARK: Display helpers

    func product(_ kind: ProProduct) -> Product? {
        products.first { $0.id == kind.rawValue }
    }

    /// e.g. "$2.50" for an annual plan priced at $29.99.
    var annualMonthlyEquivalent: String? {
        guard let annual = product(.annual), periodLabel(annual) == "year" else { return nil }
        return (annual.price / 12).formatted(annual.priceFormatStyle)
    }

    var annualSavingsPercent: Int? {
        guard let annual = product(.annual), let monthly = product(.monthly),
              periodLabel(annual) == "year", periodLabel(monthly) == "month" else { return nil }
        let full = NSDecimalNumber(decimal: monthly.price * 12).doubleValue
        guard full > 0 else { return nil }
        let pct = Int(((1 - NSDecimalNumber(decimal: annual.price).doubleValue / full) * 100).rounded())
        return pct > 0 ? pct : nil
    }

    /// "7-day" for a free-trial intro offer, else nil. Read from App Store Connect, never hardcoded.
    func trialLength(_ product: Product) -> String? {
        guard trialEligibleIDs.contains(product.id), let offer = product.subscription?.introductoryOffer,
              offer.paymentMode == .freeTrial else { return nil }
        let n = offer.period.value * offer.periodCount
        switch offer.period.unit {
        case .day: return "\(n)-day"
        case .week: return "\(n * 7)-day"
        case .month: return "\(n)-month"
        case .year: return "\(n)-year"
        @unknown default: return nil
        }
    }

    func periodLabel(_ product: Product) -> String? {
        guard let period = product.subscription?.subscriptionPeriod else { return nil }
        let unit: String
        switch period.unit {
        case .day: unit = "day"
        case .week: unit = "week"
        case .month: unit = "month"
        case .year: unit = "year"
        @unknown default: return nil
        }
        return period.value == 1 ? unit : "\(period.value) \(unit)s"
    }

    func priceLine(_ kind: ProProduct) -> String {
        guard let product = product(kind) else { return "" }
        guard let period = periodLabel(product) else { return "\(product.displayPrice) one time" }
        let equivalent = kind == .annual ? annualMonthlyEquivalent.map { " (\($0)/mo)" } ?? "" : ""
        return "\(product.displayPrice) per \(period)\(equivalent)"
    }
}
