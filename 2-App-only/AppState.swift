//  AppState.swift
//  Onboarding state, age policy, consent log, local persistence.
//  Stores NO birth date: only the resulting access tier.
//  Target membership: App only (the widget uses Models.swift + SharedStore.swift).

import SwiftUI
import Observation
import WidgetKit
import Security

// MARK: - Legal versions (bump to force re-consent)

enum LegalVersion {
    static let terms = "2026-12-07.3"
    static let privacy = "2026-12-07.4"
}

// MARK: - Age policy

enum AccessTier: String, Codable {
    /// Full features, including Co-Parenting / CloudKit.
    case full
    /// Under the minimum age: local-only, no sharing, no network, no Co-Parenting.
    case restricted
}

enum AgePolicy {
    /// Conservative GDPR-K set (16). Member states may set 13-16; 16 is the safe default.
    static let digitalConsentAge16: Set<String> = [
        "AT","BE","BG","HR","CY","CZ","DK","EE","FI","FR","DE","GR","HU","IE","IT",
        "LV","LT","LU","MT","NL","PL","PT","RO","SK","SI","ES","SE",   // EU27
        "GB","IS","LI","NO"                                            // UK + EEA
    ]
    /// Same set as ISO alpha-3 (the App Store storefront uses alpha-3).
    static let digitalConsentAge16Alpha3: Set<String> = [
        "AUT","BEL","BGR","HRV","CYP","CZE","DNK","EST","FIN","FRA","DEU","GRC","HUN","IRL","ITA",
        "LVA","LTU","LUX","MLT","NLD","POL","PRT","ROU","SVK","SVN","ESP","SWE",
        "GBR","ISL","LIE","NOR"
    ]

    static func minimumAge(region: String?) -> Int {
        if let region, digitalConsentAge16.contains(region) { return 16 }
        return 13   // COPPA
    }

    /// Strictest of device region and App Store country (device region is not residence).
    static func minimumAge(region: String?, storefrontAlpha3: String?) -> Int {
        if let s = storefrontAlpha3, digitalConsentAge16Alpha3.contains(s) { return 16 }
        return minimumAge(region: region)
    }

    // The picker and age gate must agree on the era, year and month numbering.
    static func birthCalendar(from device: Calendar = .current) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = device.locale ?? .current
        calendar.timeZone = device.timeZone
        return calendar
    }

    /// Age assuming the *youngest possible* birthday in the chosen month (last day).
    static func age(birthMonth: Int, birthYear: Int,
                    now: Date = .now, calendar: Calendar = .current) -> Int {
        let calendar = birthCalendar(from: calendar)
        guard (1...12).contains(birthMonth), birthYear > 0,
              birthYear <= calendar.component(.year, from: now) else { return 0 }
        var comps = DateComponents(year: birthYear, month: birthMonth)
        guard let first = calendar.date(from: comps),
              let days = calendar.range(of: .day, in: .month, for: first)?.count
        else { return 0 }
        comps.day = days
        guard let dob = calendar.date(from: comps) else { return 0 }
        return calendar.dateComponents([.year], from: dob, to: now).year ?? 0
    }

    static func tier(birthMonth: Int, birthYear: Int, region: String?,
                     storefrontAlpha3: String? = nil, now: Date = .now,
                     calendar: Calendar = .current) -> AccessTier {
        age(birthMonth: birthMonth, birthYear: birthYear, now: now, calendar: calendar)
            >= minimumAge(region: region, storefrontAlpha3: storefrontAlpha3) ? .full : .restricted
    }
}

/// Survives uninstall/reinstall (Keychain) so a "limited" result cannot be bypassed by deleting the app.
/// Holds no personal information, only the fact that limited mode applies.
enum AgeLock {
    private static var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.blob.agelock",
         kSecAttrAccount as String: "restricted"]
    }

    static var isLocked: Bool {
        SecItemCopyMatching(base as CFDictionary, nil) == errSecSuccess
    }

    static func lock() {
        guard !SharedConfig.isDemo, !isLocked else { return }
        var q = base
        q[kSecValueData as String] = Data("1".utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}

// MARK: - Models

struct ConsentRecord: Codable, Identifiable {
    var id = UUID()
    let termsVersion: String
    let privacyVersion: String
    let acceptedAt: Date
    let tier: AccessTier
    let appVersion: String
    let regionCode: String?
}

enum AuthProvider: String, Codable { case apple, google }

/// Local account identity. An optional Apple display name stays on this device.
struct AuthAccount: Codable {
    let provider: AuthProvider
    let userID: String          // Supabase user UUID when the cloud is configured, else the provider ID
    let signedInAt: Date
    var cloudID: UUID? { UUID(uuidString: userID) }
    var providerUserID: String? = nil   // Apple/Google's own ID (used to check Apple credential state)
    var displayName: String? = nil

    func preservingDisplayName(from previous: AuthAccount?) -> AuthAccount {
        var updated = self
        let existing = previous?.userID == userID ? previous?.displayName : nil
        let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = existing?.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.displayName = [name, saved].compactMap { $0 }.first { !$0.isEmpty }.map { String($0.prefix(100)) }
        return updated
    }

}

/// Tolerant decoding: new fields never wipe an existing user's saved state.
private struct PersistedState: Codable {
    var tier: AccessTier?
    var consents: [ConsentRecord] = []
    var profile: BlobProfile?
    var onboardingComplete = false
    var account: AuthAccount?

    init() {}

    enum CodingKeys: String, CodingKey {
        case tier, consents, profile, onboardingComplete, account
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tier = try c.decodeIfPresent(AccessTier.self, forKey: .tier)
        consents = try c.decodeIfPresent([ConsentRecord].self, forKey: .consents) ?? []
        profile = try c.decodeIfPresent(BlobProfile.self, forKey: .profile)
        onboardingComplete = try c.decodeIfPresent(Bool.self, forKey: .onboardingComplete) ?? false
        account = try c.decodeIfPresent(AuthAccount.self, forKey: .account)
    }
}

// MARK: - Store

@Observable
@MainActor
final class AppState {
    private(set) var tier: AccessTier?
    private(set) var consents: [ConsentRecord] = []
    private(set) var profile: BlobProfile?
    private(set) var onboardingComplete = false
    private(set) var account: AuthAccount?
    private(set) var cloudAccount: AuthAccount?
    @ObservationIgnored var cloudIdentityDidChange: ((AuthAccount?) -> Void)?

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let storageKey = "appState.v1"
    private static let deletionIdentityKey = "cloud.deletionIdentity"

    init(defaults: UserDefaults? = UserDefaults(suiteName: SharedConfig.appGroupID)) {
        self.defaults = SharedConfig.isDemo ? nil : (defaults ?? .standard)
        if let saved = SecureStore.get(Self.deletionIdentityKey) {
            cloudAccount = try? JSONDecoder().decode(AuthAccount.self, from: saved)
        }
        load()
        if let account, account.cloudID != nil { rememberCloudAccount(account) }
        if tier == nil && AgeLock.isLocked { tier = .restricted }   // reinstall can't reset the gate
    }

    // MARK: Derived

    /// Gate for Co-Parenting, CloudKit, sharing, nudges.
    var socialFeaturesEnabled: Bool { tier == .full }

    var purchaseAccount: AuthAccount? { canUseSocialFeatures ? account : nil }

    var allowsDeviceOnlyPro: Bool { tier == .restricted || !BackendConfig.isConfigured }

    var canUseSocialFeatures: Bool { onboardingComplete && socialFeaturesEnabled && hasCurrentConsent }

    var hasCurrentConsent: Bool {
        guard let last = consents.last else { return false }
        return last.termsVersion == LegalVersion.terms && last.privacyVersion == LegalVersion.privacy
    }

    // MARK: Actions

    /// First answer wins: re-submitting a different birthday can't bypass the gate.
    @discardableResult
    func declareAge(birthMonth: Int, birthYear: Int,
                    region: String? = Locale.current.region?.identifier,
                    storefrontAlpha3: String? = nil) -> AccessTier {
        if let tier { return tier }
        let result = AgePolicy.tier(birthMonth: birthMonth, birthYear: birthYear,
                                    region: region, storefrontAlpha3: storefrontAlpha3)
        tier = result
        if result == .restricted { AgeLock.lock() }
        save()
        return result
    }

    func recordConsent(region: String? = Locale.current.region?.identifier) {
        guard let tier else { return }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        consents.append(ConsentRecord(termsVersion: LegalVersion.terms,
                                      privacyVersion: LegalVersion.privacy,
                                      acceptedAt: .now, tier: tier,
                                      appVersion: version, regionCode: region))
        save()
    }

    @discardableResult
    func completeOnboarding(profile: BlobProfile, recoverCorruption: Bool = false) -> Bool {
        guard SharedStore.syncProfile(profile, recoverCorruption: recoverCorruption) else { return false }
        self.profile = profile
        onboardingComplete = true
        save()
        return true
    }

    // MARK: Account (lazy: only requested for Co-Parenting)

    func signIn(_ account: AuthAccount) {
        let account = account.preservingDisplayName(from: self.account ?? cloudAccount)
        self.account = account
        if account.cloudID != nil { rememberCloudAccount(account) }
        cloudIdentityDidChange?(account)
        save()
    }

    func signOut() {
        account = nil
        cloudIdentityDidChange?(nil)
        save()
    }

    // Preserve the age lock. A local reset also preserves the cloud account and its deletion target.
    func eraseEverything(keepCloudAccount: Bool = false) {
        defaults?.removeObject(forKey: storageKey)
        SharedStore.erase()
        tier = AgeLock.isLocked ? .restricted : nil
        consents = []; profile = nil; onboardingComplete = false
        if !keepCloudAccount {
            account = nil
            cloudAccount = nil
            SecureStore.delete(Self.deletionIdentityKey)
        } else if account?.cloudID == nil {
            account = nil
        }
        cloudIdentityDidChange?(account)
        if keepCloudAccount { save() }
    }

    private func rememberCloudAccount(_ account: AuthAccount) {
        cloudAccount = account
        if let data = try? JSONEncoder().encode(account) {
            SecureStore.set(data, for: Self.deletionIdentityKey)
        }
    }

    // MARK: Persistence

    private func load() {
        guard let data = defaults?.data(forKey: storageKey) else { return }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let s = try? dec.decode(PersistedState.self, from: data) else { return }
        tier = s.tier; consents = s.consents; profile = s.profile
        onboardingComplete = s.onboardingComplete
        account = s.account
    }

    private func save() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        var s = PersistedState()
        s.tier = tier; s.consents = consents; s.profile = profile
        s.onboardingComplete = onboardingComplete
        s.account = account
        if let data = try? enc.encode(s) { defaults?.set(data, forKey: storageKey) }
    }
}
