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
    case restored, nothingToRestore, failed(String)

    var message: String {
        switch self {
        case .restored: "Welcome back! Blobo Pro has been restored."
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
    private(set) var annualTrialEligible = false

    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    static let proCacheKey = "isPro"

    deinit { updatesTask?.cancel() }

    // MARK: Lifecycle

    /// Call once at launch. Listening starts first so no transaction is missed.
    func start() async {
        guard updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                guard let self else { return }
                if case .verified(let transaction) = result {
                    await transaction.finish()
                }
                await self.refreshEntitlements()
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
                fetched.first { $0.id == kind.rawValue }
            }
            if let annual = product(.annual), let sub = annual.subscription {
                annualTrialEligible = await sub.isEligibleForIntroOffer
            }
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
            case .success(.verified(let transaction)):
                await transaction.finish()
                await refreshEntitlements()
                return .success
            case .success(.unverified(_, let error)):
                return .failed(error.localizedDescription)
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
            return isPro ? .restored : .nothingToRestore
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: Entitlements

    func refreshEntitlements() async {
        var pro = false
        var activeID: String?
        var expires: Date?

        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result,
                  t.revocationDate == nil,
                  ProProduct(rawValue: t.productID) != nil else { continue }
            if let end = t.expirationDate, end < .now { continue }
            pro = true
            // Prefer a non-expiring (lifetime) entitlement when several are active.
            if activeID == nil || t.expirationDate == nil {
                activeID = t.productID
                expires = t.expirationDate
            }
        }

        let changed = (pro != isPro)
        isPro = pro
        activeProductID = activeID
        expirationDate = expires

        // Cache for the widget (it checks this instead of calling StoreKit).
        UserDefaults(suiteName: AppState.appGroupID)?.set(pro, forKey: Self.proCacheKey)
        if changed { WidgetCenter.shared.reloadAllTimelines() }
    }

    /// Send signed StoreKit proofs to associate eligible purchases with the signed-in account.
    func reconcilePurchases(userID: String) async throws {
        guard BackendConfig.isConfigured, let accountID = UUID(uuidString: userID) else { return }
        var firstError: Error?
        var recordedPurchase = false
        for await result in Transaction.currentEntitlements {
            try Task.checkCancellation()
            guard case .verified(let transaction) = result,
                  transaction.revocationDate == nil, !transaction.isUpgraded,
                  transaction.ownershipType == .purchased,
                  ProProduct(rawValue: transaction.productID) != nil,
                  transaction.appAccountToken == nil || transaction.appAccountToken == accountID else { continue }
            do {
                try await SupabaseClient.shared.invoke("reconcile-app-store", [
                    "signedTransaction": result.jwsRepresentation,
                    "userId": accountID.uuidString.lowercased(),
                ])
                recordedPurchase = true
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if let firstError, !recordedPurchase { throw firstError }
    }

    // MARK: Display helpers

    func product(_ kind: ProProduct) -> Product? {
        products.first { $0.id == kind.rawValue }
    }

    /// e.g. "$2.50" for an annual plan priced at $29.99.
    var annualMonthlyEquivalent: String? {
        guard let annual = product(.annual) else { return nil }
        return (annual.price / 12).formatted(annual.priceFormatStyle)
    }

    var annualSavingsPercent: Int? {
        guard let annual = product(.annual), let monthly = product(.monthly) else { return nil }
        let full = NSDecimalNumber(decimal: monthly.price * 12).doubleValue
        guard full > 0 else { return nil }
        let pct = Int(((1 - NSDecimalNumber(decimal: annual.price).doubleValue / full) * 100).rounded())
        return pct > 0 ? pct : nil
    }

    /// "7-day" for a free-trial intro offer, else nil. Read from App Store Connect, never hardcoded.
    func trialLength(_ product: Product) -> String? {
        guard let offer = product.subscription?.introductoryOffer,
              offer.paymentMode == .freeTrial else { return nil }
        let n = offer.period.value
        switch offer.period.unit {
        case .day: return "\(n)-day"
        case .week: return "\(n * 7)-day"
        case .month: return "\(n)-month"
        case .year: return "\(n)-year"
        @unknown default: return nil
        }
    }

    func priceLine(_ kind: ProProduct) -> String {
        guard let p = product(kind) else { return "" }
        switch kind {
        case .annual:
            let per = annualMonthlyEquivalent.map { " (\($0)/mo)" } ?? ""
            return "\(p.displayPrice)/year\(per)"
        case .monthly: return "\(p.displayPrice)/month"
        case .lifetime: return "\(p.displayPrice) one time"
        }
    }
}
