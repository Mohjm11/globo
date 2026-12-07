//  SharedStore.swift
//  State shared between the app and the widget extension via the App Group.
//  Stored as a file in the App Group container, read/written under NSFileCoordinator
//  so the app and the widget's intents can't clobber each other (read-modify-write is atomic).
//  Target membership: App + Widget.

import Foundation
import WidgetKit

enum SharedConfig {
    // Both Info.plists and entitlements expand the same project setting.
    static let appGroupID = Bundle.main.object(forInfoDictionaryKey: "BloboAppGroupID") as? String
        ?? "group.com.rabihjammal.blobo"
    static let proCacheKey = "isPro"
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
    var lastAnsweredAt: Date?

    // Shop
    var unlockedItems: Set<String> = []
    var roomTheme: RoomTheme = .cozy

    // Revive (free: 1 per week, Pro: unlimited)
    var lastReviveAt: Date?

    // In-app practice coin cap (per day)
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
    // Pro: a second blob in another language (a TogetherState used as a solo slot).
    var second: TogetherState?

    // Pro: custom widget frequency (free tier uses fixed 3 slots a day)
    var askIntervalMinutes = 60
    var activeStartHour = 7
    var activeEndHour = 22

    init() {}

    enum CodingKeys: String, CodingKey {
        case language, outfit, skinHex, blobName, createdAt, cards, answeredSlotID, feedback
        case totalAnswered, totalCorrect, coins, streak, lastActiveDay, lastAnsweredAt
        case unlockedItems, roomTheme, lastReviveAt, practiceCoinsDay, practiceCoinsToday
        case askIntervalMinutes, activeStartHour, activeEndHour
        case lifetimeCoins, lastWordID, prop, speedFeedDay, speedFeedPlaysToday, together, second
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        language = try? c.decodeIfPresent(AppLanguage.self, forKey: .language)
        outfit = v(.outfit, .none)
        skinHex = v(.skinHex, 0xF7E5A3)
        blobName = v(.blobName, "Mochi")
        createdAt = v(.createdAt, Date())
        cards = v(.cards, [:])
        answeredSlotID = try? c.decodeIfPresent(String.self, forKey: .answeredSlotID)
        feedback = try? c.decodeIfPresent(Feedback.self, forKey: .feedback)
        totalAnswered = v(.totalAnswered, 0)
        totalCorrect = v(.totalCorrect, 0)
        coins = v(.coins, 0)
        streak = v(.streak, 0)
        lastActiveDay = try? c.decodeIfPresent(Date.self, forKey: .lastActiveDay)
        lastAnsweredAt = try? c.decodeIfPresent(Date.self, forKey: .lastAnsweredAt)
        unlockedItems = v(.unlockedItems, [])
        roomTheme = v(.roomTheme, .cozy)
        lastReviveAt = try? c.decodeIfPresent(Date.self, forKey: .lastReviveAt)
        practiceCoinsDay = try? c.decodeIfPresent(Date.self, forKey: .practiceCoinsDay)
        practiceCoinsToday = v(.practiceCoinsToday, 0)
        lifetimeCoins = v(.lifetimeCoins, 0)
        lastWordID = try? c.decodeIfPresent(String.self, forKey: .lastWordID)
        prop = v(.prop, .none)
        speedFeedDay = try? c.decodeIfPresent(Date.self, forKey: .speedFeedDay)
        speedFeedPlaysToday = v(.speedFeedPlaysToday, 0)
        together = try? c.decodeIfPresent(TogetherState.self, forKey: .together)
        second = try? c.decodeIfPresent(TogetherState.self, forKey: .second)
        askIntervalMinutes = v(.askIntervalMinutes, 60)
        activeStartHour = v(.activeStartHour, 7)
        activeEndHour = v(.activeEndHour, 22)
    }

    /// The Together / second-blob slots share one shape. `.mine` has no slot state.
    func slotState(_ choice: BlobChoice) -> TogetherState? {
        switch choice {
        case .mine: return nil
        case .together: return together
        case .second: return second
        }
    }

    mutating func setSlot(_ choice: BlobChoice, _ value: TogetherState?) {
        switch choice {
        case .mine: break
        case .together: together = value
        case .second: second = value
        }
    }

    /// Wallet + grow-only lifetime counter.
    mutating func earn(_ coins: Int) {
        guard coins > 0 else { return }
        self.coins += coins
        lifetimeCoins += coins
    }

    mutating func recordActivity(at now: Date, isPro: Bool, calendar: Calendar = .current) {
        StreakRules.apply(streak: &streak, lastDay: &lastActiveDay, now: now, isPro: isPro, calendar: calendar)
    }
}

/// Streak rules. A one-day gap is forgiven for Pro (unlimited streak freezes).
enum StreakRules {
    static func apply(streak: inout Int, lastDay: inout Date?, now: Date, isPro: Bool,
                      calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        defer { lastDay = today }
        guard let last = lastDay else { streak = 1; return }
        let gap = calendar.dateComponents([.day], from: last, to: today).day ?? 0
        switch gap {
        case ..<1: break                                   // same day
        case 1: streak += 1
        case 2 where isPro: streak += 1                    // freeze used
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
    var cloudOwnerID: String?
    var linkCoins: Int?
    var linkAnswers: Int?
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

    var isPlayable: Bool { mode == .active || mode == .detachedSolo }
}

enum SharedStore {
    private static let legacyKey = "sharedState.v1"
    private static var defaults: UserDefaults {
        UserDefaults(suiteName: SharedConfig.appGroupID) ?? .standard
    }
    private static var fileURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: SharedConfig.appGroupID)?
            .appendingPathComponent("sharedState.json")
    }

    static var isPro: Bool { defaults.bool(forKey: SharedConfig.proCacheKey) }

    private static func decode(_ data: Data?) -> SharedState? {
        guard let data else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(SharedState.self, from: data)
    }

    private static func encode(_ state: SharedState) -> Data? {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        return try? enc.encode(state)
    }

    static func load() -> SharedState {
        guard let url = fileURL else {
            return decode(defaults.data(forKey: legacyKey)) ?? SharedState()
        }
        var result: SharedState?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { readURL in
            result = decode(try? Data(contentsOf: readURL))
        }
        return result ?? decode(defaults.data(forKey: legacyKey)) ?? SharedState()   // migrate old key
    }

    /// Atomic read-modify-write across processes (app + widget intents).
    @discardableResult
    static func mutate(_ body: (inout SharedState) -> Void) -> SharedState {
        guard let url = fileURL else {   // previews / missing App Group
            var s = decode(defaults.data(forKey: legacyKey)) ?? SharedState()
            body(&s)
            if let data = encode(s) { defaults.set(data, forKey: legacyKey) }
            return s
        }
        var out = SharedState()
        var error: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &error) { writeURL in
            var s = decode(try? Data(contentsOf: writeURL))
                ?? decode(defaults.data(forKey: legacyKey))
                ?? SharedState()
            body(&s)
            out = s
            if let data = encode(s) { try? data.write(to: writeURL, options: .atomic) }
        }
        return out
    }

    /// Called by the app when onboarding finishes.
    static func syncProfile(_ profile: BlobProfile) {
        mutate {
            $0.language = profile.language
            $0.outfit = profile.outfit
            $0.skinHex = profile.skinHex
            $0.blobName = profile.name
            $0.createdAt = .now
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func erase() {
        if let url = fileURL {
            var error: NSError?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &error) {
                try? FileManager.default.removeItem(at: $0)
            }
        }
        defaults.removeObject(forKey: legacyKey)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
