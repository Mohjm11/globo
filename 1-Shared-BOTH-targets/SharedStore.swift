//  SharedStore.swift
//  State shared between the app and the widget extension via the App Group.
//  Stored as a file in the App Group container, read/written under NSFileCoordinator
//  so the app and the widget's intents can't clobber each other (read-modify-write is atomic).
//  Target membership: App + Widget.

import Foundation
import WidgetKit
import os

enum SharedConfig {
    static let isDemo = Bundle.main.bundleURL.pathExtension != "appex" && CommandLine.arguments.contains("-demo")
    static let widgetKind = "BlobWidget"
    // Both Info.plists and entitlements expand the same project setting.
    static let appGroupID = Bundle.main.object(forInfoDictionaryKey: "BloboAppGroupID") as? String
        ?? "group.com.rabihjammal.blobo"
}

struct Feedback: Codable, Equatable {
    var slotID: String
    var cardID: String
    var wasCorrect: Bool
    var answeredAt: Date
    var coinsEarned: Int
    var prompt: String
    var meaning: String

    static let displaySeconds: TimeInterval = 6
    var endsAt: Date { answeredAt.addingTimeInterval(Self.displaySeconds) }
}

/// Tolerant decoding: adding a field later never wipes an existing user's progress.
struct SharedState: Codable {
    // Blob identity (written by the app after onboarding)
    var language: AppLanguage?
    var outfit: BlobOutfit = .none
    var skinHex: UInt32 = 0xF7E5A3
    var blobName: String = "Mochi"
    var createdAt = Date()

    // Learning
    var cards: [String: CardState] = [:]
    var answeredSlotID: String?
    var feedback: Feedback?
    var totalAnswered = 0
    var totalCorrect = 0

    // Game
    var coins = 0
    var streak = 0
    var lastActiveDay: Date?
    var streakTimeZoneID: String?
    var lastAnsweredAt: Date?

    // Shop
    var unlockedItems: Set<String> = []
    var roomTheme: RoomTheme = .cozy

    // Revive (free: 1 per week, Pro: unlimited)
    var lastReviveAt: Date?

    // Both reward caps reset at midnight in the original reward time zone, even while traveling.
    var rewardTimeZoneID: String?
    var practiceCoinsDay: Date?
    var practiceCoinsToday = 0

    // Economy / content
    var lifetimeCoins = 0                 // grow-only; feeds the Co-Parenting counters
    var lastWordID: String?               // "latest widget word" on the Living Room
    var prop: BlobProp = .none            // handheld prop
    var speedFeedDay: Date?
    var speedFeedPlaysToday = 0

    // Shared "Together" blob (Co-Parenting). Separate from the personal blob above.
    var together: TogetherState?
    var pendingLinkActivity: PendingLinkActivity?
    var keptCopy: TogetherState?
    // Pro: a second blob in another language (a TogetherState used as a solo slot).
    var second: TogetherState?

    // Pro: custom widget frequency (free tier uses fixed 3 slots a day)
    var askIntervalMinutes = 60
    var activeStartHour = 7
    var activeEndHour = 22

    init() {}

    enum CodingKeys: String, CodingKey {
        case language, outfit, skinHex, blobName, createdAt, cards, answeredSlotID, feedback
        case totalAnswered, totalCorrect, coins, streak, lastActiveDay, streakTimeZoneID, lastAnsweredAt
        case unlockedItems, roomTheme, lastReviveAt, rewardTimeZoneID, practiceCoinsDay, practiceCoinsToday
        case askIntervalMinutes, activeStartHour, activeEndHour
        case lifetimeCoins, lastWordID, prop, speedFeedDay, speedFeedPlaysToday, together, second, keptCopy, pendingLinkActivity
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T {
            (try c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        language = try c.decodeIfPresent(AppLanguage.self, forKey: .language)
        outfit = try v(.outfit, .none)
        skinHex = try v(.skinHex, 0xF7E5A3)
        blobName = try v(.blobName, "Mochi")
        createdAt = try v(.createdAt, Date())
        cards = try v(.cards, [:])
        answeredSlotID = try c.decodeIfPresent(String.self, forKey: .answeredSlotID)
        feedback = try c.decodeIfPresent(Feedback.self, forKey: .feedback)
        totalAnswered = try v(.totalAnswered, 0)
        totalCorrect = try v(.totalCorrect, 0)
        coins = try v(.coins, 0)
        streak = try v(.streak, 0)
        streakTimeZoneID = try c.decodeIfPresent(String.self, forKey: .streakTimeZoneID)
        lastActiveDay = try c.decodeIfPresent(Date.self, forKey: .lastActiveDay)
        lastAnsweredAt = try c.decodeIfPresent(Date.self, forKey: .lastAnsweredAt)
        unlockedItems = try v(.unlockedItems, [])
        roomTheme = try v(.roomTheme, .cozy)
        lastReviveAt = try c.decodeIfPresent(Date.self, forKey: .lastReviveAt)
        rewardTimeZoneID = try c.decodeIfPresent(String.self, forKey: .rewardTimeZoneID)
        practiceCoinsDay = try c.decodeIfPresent(Date.self, forKey: .practiceCoinsDay)
        practiceCoinsToday = try v(.practiceCoinsToday, 0)
        lifetimeCoins = try v(.lifetimeCoins, 0)
        lastWordID = try c.decodeIfPresent(String.self, forKey: .lastWordID)
        prop = try v(.prop, .none)
        speedFeedDay = try c.decodeIfPresent(Date.self, forKey: .speedFeedDay)
        speedFeedPlaysToday = try v(.speedFeedPlaysToday, 0)
        together = try c.decodeIfPresent(TogetherState.self, forKey: .together)
        pendingLinkActivity = try c.decodeIfPresent(PendingLinkActivity.self, forKey: .pendingLinkActivity)
        keptCopy = try c.decodeIfPresent(TogetherState.self, forKey: .keptCopy)
        if together?.mode == .detachedSolo {
            keptCopy = keptCopy ?? together
            together = nil
        }
        second = try c.decodeIfPresent(TogetherState.self, forKey: .second)
        askIntervalMinutes = try v(.askIntervalMinutes, 60)
        activeStartHour = try v(.activeStartHour, 7)
        activeEndHour = try v(.activeEndHour, 22)
    }

    /// The Together / second-blob slots share one shape. `.mine` has no slot state.
    func slotState(_ choice: BlobChoice) -> TogetherState? {
        switch choice {
        case .mine: return nil
        case .together: return together
        case .second: return second
        case .keptCopy: return keptCopy
        }
    }

    mutating func setSlot(_ choice: BlobChoice, _ value: TogetherState?) {
        switch choice {
        case .mine: break
        case .together: together = value
        case .second: second = value
        case .keptCopy: keptCopy = value
        }
    }

    mutating func beginRewardDay(at now: Date, previous: Date?, calendar: Calendar) -> Date {
        if rewardTimeZoneID == nil { rewardTimeZoneID = calendar.timeZone.identifier }
        return rewardDay(at: now, previous: previous, calendar: calendar)
    }

    /// Keep old counters when a legacy save uses a different midnight. Its original
    /// time zone is unknown, so allow a full day before granting a fresh allowance.
    func rewardDay(at now: Date, previous: Date?, calendar: Calendar) -> Date {
        var fixed = calendar
        if let rewardTimeZoneID, let zone = TimeZone(identifier: rewardTimeZoneID) {
            fixed.timeZone = zone
        }
        let today = fixed.startOfDay(for: now)
        if let previous, previous < today, fixed.startOfDay(for: previous) != previous,
           now.timeIntervalSince(previous) < 86_400 {
            return previous
        }
        return today
    }

    /// Wallet + grow-only lifetime counter.
    mutating func earn(_ coins: Int) {
        guard coins > 0 else { return }
        self.coins = Self.add(coins, to: self.coins)
        lifetimeCoins = Self.add(coins, to: lifetimeCoins)
    }

    static func add(_ amount: Int, to count: Int) -> Int {
        let (sum, overflow) = max(0, count).addingReportingOverflow(amount)
        return overflow ? Int.max : sum
    }

    /// Use one local day boundary across travel and relaunches, including DST changes.
    func streakCalendar(_ calendar: Calendar) -> Calendar {
        var fixed = calendar
        if let id = streakTimeZoneID ?? rewardTimeZoneID, let zone = TimeZone(identifier: id) {
            fixed.timeZone = zone
        }
        return fixed
    }

    mutating func recordActivity(at now: Date, isPro: Bool, calendar: Calendar = .current) {
        let fixed = streakCalendar(calendar)
        streakTimeZoneID = fixed.timeZone.identifier
        StreakRules.apply(streak: &streak, lastDay: &lastActiveDay, now: now, isPro: isPro, calendar: fixed)
    }
}

/// Streak rules. A one-day gap is forgiven for Pro (unlimited streak freezes).
enum StreakRules {
    static func apply(streak: inout Int, lastDay: inout Date?, now: Date, isPro: Bool,
                      calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        if let lastDay, today <= lastDay { return }
        guard let last = lastDay else { streak = 1; lastDay = today; return }
        let gap: Int
        if calendar.startOfDay(for: last) == last {
            gap = calendar.dateComponents([.day], from: last, to: today).day ?? 0
        } else {
            // A legacy save may have only a midnight from an unknown time zone.
            // Count complete days once before switching to the saved calendar.
            let elapsed = now.timeIntervalSince(last)
            guard elapsed >= 86_400 else { return }
            gap = Int(min(3, elapsed / 86_400))
        }
        lastDay = today
        switch gap {
        case ..<1: break                                   // same day
        case 1: streak = SharedState.add(1, to: streak)
        case 2 where isPro: streak = SharedState.add(1, to: streak)                    // freeze used
        default: streak = 1
        }
    }
}

enum TogetherMode: String, Codable {
    case active          // host's Pro is active: full play
    case readOnly        // grace period or link ended: view only
    case frozen          // frozen until the host renews
    case detachedSolo    // kept as a local copy after the link ended
}

/// The shared blob as seen on THIS device (written by the Co-Parenting sync, played by the widget).
struct TogetherState: Codable, Equatable {
    var linkID: UUID?
    var accessUntil: Date?
    var accessVerifiedAt: Date?
    var answerGeneration: UUID?
    var cloudOwnerID: String?
    var linkCoins: Int?
    var linkAnswers: Int?
    // Last server total for both parents. Never send this as a device counter.
    var syncedTotalCoins: Int?
    var language: AppLanguage = .french
    var name = "Mochi"
    var outfit: BlobOutfit = .none
    var skinHex: UInt32 = 0xF7E5A3
    var createdAt = Date()
    var streak = 0
    var lastActiveDay: Date?
    var lastAnsweredAt: Date?
    var answeredSlotID: String?
    var feedback: Feedback?
    var mode: TogetherMode = .active
    var note: String?
    var partnerNudgeKind: String?
    var partnerNudgeAt: Date?

    var isPlayable: Bool { isPlayable(at: .now) }

    func isPlayable(at date: Date) -> Bool {
        if mode == .detachedSolo { return true }
        guard mode == .active else { return false }
        if linkID != nil {
            guard let accessVerifiedAt, let accessUntil else { return false }
            return accessVerifiedAt <= date && date < accessUntil
        }
        return true
    }
}

/// Keep only the cumulative counters and last answered slot through reauthentication.
struct PendingLinkActivity: Codable {
    let linkID: UUID
    let ownerID: String
    let coins: Int
    let answers: Int
    let answeredSlotID: String?
}

/// Batch app-side updates. The timeline provider never requests a reload, and
/// WidgetKit automatically refreshes an interactive widget after an answer.
enum WidgetRefresh {
    @MainActor private static var scheduled = false

    static func request() {
        guard !SharedConfig.isDemo else { return }
        Task { @MainActor in
            guard !scheduled else { return }
            scheduled = true
            try? await Task.sleep(for: .milliseconds(500))
            scheduled = false
            WidgetCenter.shared.reloadTimelines(ofKind: SharedConfig.widgetKind)
        }
    }
}

enum SharedStore {
    static let maximumStateBytes = 256 * 1024
    private static let fallbackLock = NSLock()
    // Process-local only. Demo reads, writes and resets never reach the app group.
    private static let demoState = SharedConfig.isDemo ? OSAllocatedUnfairLock(initialState: SharedState()) : nil
    private static let isExtension = Bundle.main.bundleURL.pathExtension == "appex"
    private static let legacyKey = "sharedState.v1"
    private static var defaults: UserDefaults {
        UserDefaults(suiteName: SharedConfig.appGroupID) ?? .standard
    }
    private static var fileURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: SharedConfig.appGroupID)?
            .appendingPathComponent("sharedState.json")
    }

    static func decode(_ data: Data?) -> SharedState? {
        guard let data, data.count <= maximumStateBytes else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(SharedState.self, from: data)
    }

    private static func encode(_ state: SharedState) -> Data? {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(state), data.count <= maximumStateBytes else { return nil }
        return data
    }

    private enum ReadResult {
        case missing, corrupt, unavailable, value(SharedState)
    }

    private static func read(_ url: URL) -> ReadResult {
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: maximumStateBytes + 1)
            guard let state = decode(data) else { return .corrupt }
            return .value(state)
        } catch let error as NSError {
            let missing = error.domain == NSCocoaErrorDomain
                && [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(error.code)
            return missing ? .missing : .unavailable
        }
    }

    private static func readLegacy() -> ReadResult {
        // Only the app migrates defaults. UserDefaults returns the whole Data
        // value before its size can be checked.
        guard !isExtension, let value = defaults.object(forKey: legacyKey) else { return .missing }
        return decode(value as? Data).map(ReadResult.value) ?? .corrupt
    }

    private static func readableState(_ result: ReadResult) -> SharedState? {
        switch result {
        case .value(let state): return state
        case .missing: return SharedState()
        case .corrupt, .unavailable: return nil
        }
    }

    private static func eraseMarker(for url: URL) -> URL { url.appendingPathExtension("erased") }

    private static func isErasePending(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: eraseMarker(for: url).path)
    }

    static func migrateLegacyIfNeeded() {
        guard !SharedConfig.isDemo, !isExtension, let url = fileURL, !FileManager.default.fileExists(atPath: url.path) else { return }
        if case .value = readLegacy(), mutate({ _ in }) != nil { WidgetRefresh.request() }
    }

    enum Health: Equatable { case ready, corrupt, unavailable }

    static func snapshot() -> (state: SharedState, health: Health) {
        if let demoState {
            return demoState.withLock { ($0, .ready) }
        }
        var result = ReadResult.unavailable
        if let url = fileURL {
            var error: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { readURL in
                if isErasePending(at: readURL) {
                    result = .missing
                } else {
                    result = read(readURL)
                    if case .missing = result { result = readLegacy() }
                }
            }
        } else {
            result = readLegacy()
        }
        switch result {
        case .value(let state): return (state, .ready)
        case .missing: return (SharedState(), .ready)
        case .corrupt: return (SharedState(), .corrupt)
        case .unavailable: return (SharedState(), .unavailable)
        }
    }

    static func load() -> SharedState { snapshot().state }

    /// Atomic read-modify-write across the app and widget. Never replace unreadable progress.
    @discardableResult
    static func mutate(recoverCorruption: Bool = false, _ body: (inout SharedState) -> Void) -> SharedState? {
        if let demoState {
            return demoState.withLock { state in
                body(&state)
                return state
            }
        }
        func initialState(_ result: ReadResult) -> SharedState? {
            if recoverCorruption, case .corrupt = result { return SharedState() }
            return readableState(result)
        }
        guard let url = fileURL else {
            fallbackLock.lock()
            defer { fallbackLock.unlock() }
            guard !isExtension, var state = initialState(readLegacy()) else { return nil }
            body(&state)
            guard let data = encode(state) else { return nil }
            defaults.set(data, forKey: legacyKey)
            return state
        }
        var out: SharedState?
        var error: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &error) { writeURL in
            let erasing = isErasePending(at: writeURL)
            let result = erasing ? .missing : read(writeURL)
            let state: SharedState?
            switch result {
            case .missing:
                // An old widget action must wait for the app to adopt or migrate a blob.
                guard !isExtension else { return }
                state = initialState(erasing ? .missing : readLegacy())
            default:
                state = initialState(result)
            }
            guard var state else { return }
            body(&state)
            if let data = encode(state) {
                do {
                    try data.write(to: writeURL, options: .atomic)
                    if !isExtension { defaults.removeObject(forKey: legacyKey) }
                    if erasing { try FileManager.default.removeItem(at: eraseMarker(for: writeURL)) }
                    out = state
                } catch {
                    // Atomic replacement and the erase marker keep failed writes hidden.
                }
            }
        }
        return out
    }

    @discardableResult
    static func syncProfile(_ profile: BlobProfile, recoverCorruption: Bool = false) -> Bool {
        guard mutate(recoverCorruption: recoverCorruption, {
            $0.language = profile.language
            $0.outfit = profile.outfit
            $0.skinHex = profile.skinHex
            $0.blobName = profile.name
            $0.createdAt = .now
        }) != nil else { return false }
        WidgetRefresh.request()
        return true
    }

    static func erase() {
        if let demoState {
            demoState.withLock { $0 = SharedState() }
            return
        }
        if let url = fileURL {
            defaults.removeObject(forKey: legacyKey)
            var error: NSError?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &error) { writeURL in
                do {
                    try FileManager.default.removeItem(at: writeURL)
                    try? FileManager.default.removeItem(at: eraseMarker(for: writeURL))
                } catch CocoaError.fileNoSuchFile {
                    try? FileManager.default.removeItem(at: eraseMarker(for: writeURL))
                } catch {
                    // Hide an inaccessible file until the app can replace it with fresh state.
                    try? Data().write(to: eraseMarker(for: writeURL), options: .atomic)
                }
            }
            if error != nil { try? Data().write(to: eraseMarker(for: url), options: .atomic) }
        } else {
            fallbackLock.lock()
            defaults.removeObject(forKey: legacyKey)
            fallbackLock.unlock()
        }
        WidgetRefresh.request()
    }
}
