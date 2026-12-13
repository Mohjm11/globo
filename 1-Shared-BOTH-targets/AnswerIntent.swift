//  AnswerIntent.swift
//  Single-tap answers from the home screen (no keyboard, no app launch), widget configuration
//  (theme + which blob), grading, and in-app practice scoring.
//  Target membership: Widget extension + App.

import AppIntents
import Foundation
import Security
import StoreKit
import WidgetKit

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

/// The app publishes server-confirmed lineages in the shared Keychain. Each
/// process also verifies the current StoreKit transaction before granting Pro.
struct LocalPurchaseAccess: Codable, Equatable {
    struct Coverage: Codable, Equatable {
        let environment: String
        let originalTransactionId: String
        let validUntil: Date?
    }

    var accountID: UUID?
    var allowsDeviceOnlyPurchases = false
    var coverage: [Coverage] = []

    func validUntil(for transaction: Transaction) -> Date? {
        guard transaction.revocationDate == nil, !transaction.isUpgraded,
              ProProduct(rawValue: transaction.productID) != nil,
              accountID == nil || transaction.ownershipType == .purchased else { return nil }
        return validUntil(environment: transaction.environment.rawValue, originalID: transaction.originalID,
                          token: transaction.appAccountToken, storeExpiry: transaction.expirationDate)
    }

    func validUntil(environment: String, originalID: UInt64, token: UUID?, storeExpiry: Date?) -> Date? {
        let storeEnd = storeExpiry ?? .distantFuture
        guard let accountID else { return allowsDeviceOnlyPurchases && token == nil ? storeEnd : nil }
        guard token == nil || token == accountID,
              let match = coverage.first(where: {
                  $0.environment == environment && $0.originalTransactionId == String(originalID)
              }) else { return nil }
        return min(storeEnd, match.validUntil ?? .distantFuture)
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrAccessGroup as String: SharedConfig.appGroupID,
         kSecAttrService as String: "app.blob.purchase",
         kSecAttrAccount as String: "current"]
    }

    static func read() -> Self? {
        guard !SharedConfig.isDemo else { return nil }
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, data.count <= 16 * 1024 else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func publish() {
        guard !SharedConfig.isDemo else { return }
        guard let data = try? JSONEncoder().encode(self) else { return }
        let value = [kSecValueData as String: data]
        let query = Self.query
        let status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(item as CFDictionary, nil)
        } else if status != errSecSuccess {
            SecItemDelete(query as CFDictionary)
        }
    }
}

enum WidgetPurchaseAccess {
    static func validUntil() async -> Date? {
        // Keep only the best expiry for a stable account snapshot. A sign-out or
        // coverage change during StoreKit enumeration invalidates the result.
        guard let access = LocalPurchaseAccess.read(),
              access.allowsDeviceOnlyPurchases || !access.coverage.isEmpty else { return nil }
        var best: Date?
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result, let end = access.validUntil(for: transaction) {
                best = max(best ?? end, end)
            }
        }
        return LocalPurchaseAccess.read() == access ? best : nil
    }
}

// MARK: - Widget configuration

enum WidgetTheme: String, AppEnum {
    case light, dark, pastel

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Theme"
    static let caseDisplayRepresentations: [WidgetTheme: DisplayRepresentation] = [
        .light: "Light",
        .dark: "Dark",
        .pastel: "Pastel Aesthetic",
    ]
}

/// Multi-blob home screens: add several widgets and point each at a different blob.
enum BlobChoice: String, AppEnum {
    case mine, together, second, keptCopy

    var setupHint: String {
        switch self {
        case .mine: "Open Blobo to adopt me!"
        case .together: "Co-parent a blob in the app first."
        case .second: "Add a second blob in Settings (Blobo Pro)."
        case .keptCopy: "When co-parenting ends, tap “Keep a copy” in Blobo."
        }
    }

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Blob"
    static let caseDisplayRepresentations: [BlobChoice: DisplayRepresentation] = [
        .mine: "My blob",
        .together: "Our blob (Co-Parenting)",
        .second: "My second blob (Pro)",
        .keptCopy: "My saved blob",
    ]
}

struct BlobWidgetConfigIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Blobo Widget"
    static let description = IntentDescription("Choose how your blob looks and which blob to show.")

    @Parameter(title: "Theme", default: .pastel)
    var theme: WidgetTheme

    @Parameter(title: "Blob", default: .mine)
    var blob: BlobChoice
}

// MARK: - Grading

enum AnswerEngine {
    static let baseCoins = 5

    static func generation(for slot: BlobChoice, state: SharedState) -> String {
        if slot == .mine { return String(state.createdAt.timeIntervalSinceReferenceDate) }
        guard let snapshot = state.slotState(slot) else { return "" }
        return snapshot.answerGeneration?.uuidString
            ?? String(snapshot.createdAt.timeIntervalSinceReferenceDate)
    }

    static func submit(questionID: String, slotID: String, windowID: String, generation: String, choice: Int,
                       slot: BlobChoice = .mine, isPro: Bool, now: Date = .now) {
        SharedStore.mutate { state in
            submit(questionID: questionID, slotID: slotID, windowID: windowID, generation: generation,
                   choice: choice, slot: slot, isPro: isPro, now: now, state: &state)
        }
    }

    static func submit(questionID: String, slotID: String, windowID: String, generation: String, choice: Int,
                       slot: BlobChoice, isPro: Bool, now: Date, state s: inout SharedState) {
        guard generation == Self.generation(for: slot, state: s),
              let window = SlotScheduler.current(at: now, state: s, isPro: isPro), window.id == slotID, window.answerWindowID == windowID,
              let language = slot == .mine ? s.language : s.slotState(slot)?.language,
              let question = QuestionEngine.question(slot: window, language: language, state: s),
              question.id == questionID, question.choices.indices.contains(choice) else { return }
        let cardID = question.cardID
        let isCorrect = choice == question.correctIndex
        if slot != .mine {
            guard let t = s.slotState(slot), t.isPlayable(at: now), !window.alreadyAnswered(t.answeredSlotID, feedback: t.feedback) else { return }
            if slot == .second && !isPro { return }
        } else {
            guard !window.alreadyAnswered(s.answeredSlotID, feedback: s.feedback) else { return }   // ignore double taps
        }

        var card = s.cards[cardID] ?? CardState.new(id: cardID, now: now)
        SM2.review(&card, correct: isCorrect, now: now)
        s.cards[cardID] = card

        let earned = isCorrect ? baseCoins * (isPro ? 2 : 1) : 0
        s.earn(earned)
        s.totalAnswered = SharedState.add(1, to: s.totalAnswered)
        if isCorrect { s.totalCorrect = SharedState.add(1, to: s.totalCorrect) }
        s.recordActivity(at: now, isPro: isPro)
        s.lastWordID = cardID

        let entry = VocabLibrary.shared.entry(id: cardID, language: slot == .mine ? s.language : s.slotState(slot)?.language)
        let feedback = Feedback(slotID: slotID, cardID: cardID, wasCorrect: isCorrect,
                                answeredAt: now, coinsEarned: earned,
                                prompt: entry?.text ?? "", meaning: entry?.meaning ?? "")
        if slot != .mine, var t = s.slotState(slot) {
            if slot == .together, t.linkID != nil, t.cloudOwnerID != nil {
                t.linkCoins = SharedState.add(earned, to: t.linkCoins ?? 0)
                t.linkAnswers = SharedState.add(1, to: t.linkAnswers ?? 0)
            }
            t.answeredSlotID = slotID
            t.lastAnsweredAt = now
            t.feedback = feedback
            var calendar = s.streakCalendar(.current)
            // The server records linked activity by UTC date.
            if t.linkID != nil { calendar.timeZone = .gmt }
            StreakRules.apply(streak: &t.streak, lastDay: &t.lastActiveDay, now: now,
                              isPro: isPro, calendar: calendar)
            s.setSlot(slot, t)
        } else {
            s.answeredSlotID = slotID
            s.lastAnsweredAt = now
            s.feedback = feedback
        }
    }
}

// MARK: - Intent behind every answer button

struct AnswerQuestionIntent: AppIntent {
    static let title: LocalizedStringResource = "Answer Question"
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Question") var questionID: String
    @Parameter(title: "Slot") var slotID: String
    @Parameter(title: "Answer window") var windowID: String
    @Parameter(title: "Choice") var choice: Int
    @Parameter(title: "Blob generation") var generation: String
    @Parameter(title: "Blob") var blob: BlobChoice

    init() {}

    init(questionID: String, slotID: String, windowID: String, generation: String, choice: Int, blob: BlobChoice) {
        self.questionID = questionID
        self.slotID = slotID
        self.windowID = windowID
        self.generation = generation
        self.choice = choice
        self.blob = blob
    }

    func perform() async throws -> some IntentResult {
        let expiry = await WidgetPurchaseAccess.validUntil()
        let now = Date.now
        AnswerEngine.submit(questionID: questionID, slotID: slotID, windowID: windowID, generation: generation,
                            choice: choice, slot: blob, isPro: expiry.map { now < $0 } ?? false, now: now)
        return .result()   // WidgetKit reloads the timeline after an in-widget intent
    }
}

// MARK: - In-app practice (unlimited, small capped coin reward)

extension AnswerEngine {
    static let practiceCoinsPerCorrect = 1
    static let practiceDailyCoinCap = 30   // base coins, before the Pro 2x multiplier

    /// Updates SM-2, streak and care timer. Returns the coins earned for this answer.
    @discardableResult
    static func submitPractice(cardID: String, isCorrect: Bool, isPro: Bool, awardCoins: Bool = true,
                               now: Date = .now, calendar: Calendar = .current) -> Int {
        var earned = 0
        guard SharedStore.mutate({ s in
            var card = s.cards[cardID] ?? CardState.new(id: cardID, now: now)
            SM2.review(&card, correct: isCorrect, now: now)
            s.cards[cardID] = card
            s.totalAnswered = SharedState.add(1, to: s.totalAnswered)
            if isCorrect { s.totalCorrect = SharedState.add(1, to: s.totalCorrect) }
            s.recordActivity(at: now, isPro: isPro)
            s.lastAnsweredAt = now
            s.lastWordID = cardID

            guard awardCoins else { return }
            let today = s.beginRewardDay(at: now, previous: s.practiceCoinsDay, calendar: calendar)
            let lastRewardDay = s.practiceCoinsDay ?? .distantPast
            guard today >= lastRewardDay else { return }
            if today > lastRewardDay { s.practiceCoinsDay = today; s.practiceCoinsToday = 0 }
            if isCorrect && s.practiceCoinsToday < practiceDailyCoinCap {
                s.practiceCoinsToday += practiceCoinsPerCorrect
                earned = practiceCoinsPerCorrect * (isPro ? 2 : 1)
                s.earn(earned)
            }
        }) != nil else { return 0 }
        WidgetRefresh.request()
        return earned
    }
}
