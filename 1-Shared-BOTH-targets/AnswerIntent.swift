//  AnswerIntent.swift
//  Single-tap answers from the home screen (no keyboard, no app launch), widget configuration
//  (theme + which blob), grading, and in-app practice scoring.
//  Target membership: Widget extension + App.

import AppIntents
import WidgetKit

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
    case mine, together, second

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Blob"
    static let caseDisplayRepresentations: [BlobChoice: DisplayRepresentation] = [
        .mine: "My blob",
        .together: "Our blob (Co-Parenting)",
        .second: "My second blob (Pro)",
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

    static func submit(cardID: String, slotID: String, isCorrect: Bool,
                       slot: BlobChoice = .mine, now: Date = .now) {
        let isPro = SharedStore.isPro
        SharedStore.mutate { s in
            if slot != .mine {
                guard let t = s.slotState(slot), t.isPlayable, t.answeredSlotID != slotID else { return }
                if slot == .second && !isPro { return }
            } else {
                guard s.answeredSlotID != slotID else { return }   // ignore double taps
            }

            var card = s.cards[cardID] ?? CardState.new(id: cardID, now: now)
            SM2.review(&card, correct: isCorrect, now: now)
            s.cards[cardID] = card

            let earned = isCorrect ? baseCoins * (isPro ? 2 : 1) : 0
            s.earn(earned)
            s.totalAnswered += 1
            if isCorrect { s.totalCorrect += 1 }
            s.recordActivity(at: now, isPro: isPro)
            s.lastWordID = cardID

            let entry = VocabLibrary.shared.entry(id: cardID, language: slot == .mine ? s.language : s.slotState(slot)?.language)
            let feedback = Feedback(slotID: slotID, cardID: cardID, wasCorrect: isCorrect,
                                    answeredAt: now, coinsEarned: earned,
                                    prompt: entry?.text ?? "", meaning: entry?.meaning ?? "")
            if slot != .mine, var t = s.slotState(slot) {
                if slot == .together, t.linkID != nil, t.cloudOwnerID != nil {
                    t.linkCoins = (t.linkCoins ?? 0) + earned
                    t.linkAnswers = (t.linkAnswers ?? 0) + 1
                }
                t.answeredSlotID = slotID
                t.lastAnsweredAt = now
                t.feedback = feedback
                StreakRules.apply(streak: &t.streak, lastDay: &t.lastActiveDay, now: now, isPro: isPro)
                s.setSlot(slot, t)
            } else {
                s.answeredSlotID = slotID
                s.lastAnsweredAt = now
                s.feedback = feedback
            }
        }
    }
}

// MARK: - Intent behind every answer button

struct AnswerQuestionIntent: AppIntent {
    static let title: LocalizedStringResource = "Answer Question"
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Card") var cardID: String
    @Parameter(title: "Slot") var slotID: String
    @Parameter(title: "Correct") var isCorrect: Bool
    @Parameter(title: "Blob") var blob: BlobChoice

    init() {}

    init(cardID: String, slotID: String, isCorrect: Bool, blob: BlobChoice = .mine) {
        self.cardID = cardID
        self.slotID = slotID
        self.isCorrect = isCorrect
        self.blob = blob
    }

    func perform() async throws -> some IntentResult {
        AnswerEngine.submit(cardID: cardID, slotID: slotID, isCorrect: isCorrect, slot: blob)
        return .result()   // WidgetKit reloads the timeline after an in-widget intent
    }
}

// MARK: - In-app practice (unlimited, small capped coin reward)

extension AnswerEngine {
    static let practiceCoinsPerCorrect = 1
    static let practiceDailyCoinCap = 30   // base coins, before the Pro 2x multiplier

    /// Updates SM-2, streak and care timer. Returns the coins earned for this answer.
    @discardableResult
    static func submitPractice(cardID: String, isCorrect: Bool, awardCoins: Bool = true,
                               now: Date = .now, calendar: Calendar = .current) -> Int {
        let isPro = SharedStore.isPro
        var earned = 0
        SharedStore.mutate { s in
            var card = s.cards[cardID] ?? CardState.new(id: cardID, now: now)
            SM2.review(&card, correct: isCorrect, now: now)
            s.cards[cardID] = card
            s.totalAnswered += 1
            if isCorrect { s.totalCorrect += 1 }
            s.recordActivity(at: now, isPro: isPro)
            s.lastAnsweredAt = now
            s.lastWordID = cardID

            guard awardCoins else { return }
            let today = calendar.startOfDay(for: now)
            if s.practiceCoinsDay != today { s.practiceCoinsDay = today; s.practiceCoinsToday = 0 }
            if isCorrect && s.practiceCoinsToday < practiceDailyCoinCap {
                s.practiceCoinsToday += practiceCoinsPerCorrect
                earned = practiceCoinsPerCorrect * (isPro ? 2 : 1)
                s.earn(earned)
            }
        }
        WidgetCenter.shared.reloadAllTimelines()
        return earned
    }
}
