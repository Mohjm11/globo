//  StoreManager.swift
//  Zero-dependency StoreKit 2: products, purchase, Transaction.updates, entitlements, restore.
//  Target membership: App only (the widget reads the cached isPro flag from the App Group).

import StoreKit
import WidgetKit
import Observation

enum ProProduct: String, CaseIterable {
    // TODO: replace with your real product IDs from App Store Connect.
    case annual   = "com.example.blobapp.pro.annual"
    case monthly  = "com.example.blobapp.pro.monthly"
    case lifetime = "com.example.blobapp.pro.lifetime"

    var title: String {
        switch self {
        case .annual: "Annual"
        case .monthly: "Monthly"
        case .lifetime: "Lifetime"
        }
    }
}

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
    private(set) var isPro = false
    private(set) var activeProductID: String?
    private(set) var expirationDate: Date?
    private(set) var willAutoRenew: Bool?
    private(set) var trialEligibleIDs: Set<String> = []

    @ObservationIgnored var cloudAccount: (() -> AuthAccount?)?
    @ObservationIgnored var reportCloudError: ((Error) -> Void)?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private var entitlementRead = UUID()
    @ObservationIgnored private var updatesTask: Task<Void, Never>?

    deinit { updatesTask?.cancel(); expiryTask?.cancel() }

    // MARK: Lifecycle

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
        await loadProducts()
        await refreshEntitlements()
    }

    func loadProducts() async {
        loadState = .loading
        do {
            let fetched = try await Product.products(for: ProProduct.allCases.map(\.rawValue))
            products = ProProduct.allCases.compactMap { kind in
                fetched.first { product in
                    product.id == kind.rawValue &&
                        product.type == (kind == .lifetime ? .nonConsumable : .autoRenewable)
                }
            }
            var eligible: Set<String> = []
            for product in products {
                if let subscription = product.subscription, await subscription.isEligibleForIntroOffer {
                    eligible.insert(product.id)
                }
            }
            trialEligibleIDs = eligible
            loadState = products.isEmpty ? .failed("Plans aren't available right now.") : .loaded
        } catch {
            loadState = .failed(error.localizedDescription)
        }
    }

    // MARK: Purchase / Restore

    /// `accountToken` = the user's cloud UUID. It lets App Store Server Notifications map a purchase to a host.
    func purchase(_ product: Product, accountToken: UUID? = nil) async -> PurchaseOutcome {
        do {
            let options: Set<Product.PurchaseOption> = accountToken.map { [.appAccountToken($0)] } ?? []
            switch try await product.purchase(options: options) {
            case .success(let proof):
                if case .verified(let transaction) = proof {
                    await transaction.finish()
                    await refreshEntitlements()
                    await syncCloudPurchase(proof)
                    return .success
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
        do {
            try await AppStore.sync()
            await refreshEntitlements()
            await syncCloudPurchase()
            if isPro { return .restored }
            var foundPurchase = false
            for product in ProProduct.allCases {
                if case .verified(let transaction)? = await Transaction.latest(for: product.rawValue) {
                    foundPurchase = true
                    if let expiry = transaction.expirationDate, expiry <= .now, transaction.revocationDate == nil {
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
        var best: Transaction?
        let defaults = UserDefaults(suiteName: AppState.appGroupID)
        var lastEnd = defaults?.object(forKey: "lastSubscriptionEnd") as? Date

        for product in ProProduct.allCases {
            if case .verified(let latest)? = await Transaction.latest(for: product.rawValue),
               latest.revocationDate == nil, let expiry = latest.expirationDate,
               expiry > (lastEnd ?? .distantPast) {
                lastEnd = expiry
            }
        }

        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  transaction.revocationDate == nil, !transaction.isUpgraded,
                  ProProduct(rawValue: transaction.productID) != nil else { continue }
            if let expiry = transaction.expirationDate, expiry > (lastEnd ?? .distantPast) {
                lastEnd = expiry
            }
            let expiry = transaction.expirationDate ?? .distantFuture
            if expiry > .now, best == nil || expiry > (best?.expirationDate ?? .distantFuture) {
                best = transaction
            }
        }
        let renewal = await verifiedRenewal(for: best)
        guard entitlementRead == read else { return }

        let activeUntil = best.map { $0.expirationDate ?? .distantFuture }
        let changed = isPro != (best != nil) || SharedStore.proExpiresAt != activeUntil
        isPro = best != nil
        activeProductID = best?.productID
        willAutoRenew = renewal
        expirationDate = best?.expirationDate ?? (best == nil ? lastEnd : nil)
        defaults?.set(lastEnd, forKey: "lastSubscriptionEnd")
        SharedStore.cachePro(until: activeUntil)
        if changed { WidgetCenter.shared.reloadAllTimelines() }
        expiryTask?.cancel()
        if let end = best?.expirationDate {
            expiryTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
                    await self?.refreshEntitlements()
                } catch {}
            }
        }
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
        guard let account = cloudAccount?() else { return }
        do {
            try await reconcilePurchases(userID: account.userID, proof: proof)
        } catch {
            if cloudAccount?()?.signedInAt == account.signedInAt { reportCloudError?(error) }
        }
    }

    /// Submit verified proofs even when expired or revoked so Apple history can close stale coverage.
    func reconcilePurchases(userID: String, proof: VerificationResult<Transaction>? = nil) async throws {
        guard BackendConfig.isConfigured, let accountID = UUID(uuidString: userID) else { return }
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
            if let cloudAccount, cloudAccount()?.cloudID != accountID { return }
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
        if let firstError { throw firstError }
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
