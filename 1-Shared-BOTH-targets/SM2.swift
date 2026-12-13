//  SM2.swift
//  On-device SM-2 spaced repetition. Zero server cost.
//  Target membership: App + Widget.

import Foundation

struct CardState: Codable, Hashable {
    let id: String
    var ease: Double = 2.5
    var intervalDays: Int = 0
    var repetitions: Int = 0
    var lapses: Int = 0
    /// Total correct answers ever (drives the Language Passport stickers).
    var correctCount: Int = 0
    var due: Date
    var lastReviewed: Date?

    init(id: String, due: Date) {
        self.id = id
        self.due = due
    }

    enum CodingKeys: String, CodingKey {
        case id, ease, intervalDays, repetitions, lapses, correctCount, due, lastReviewed
    }

    /// Tolerant: older saves without `correctCount` still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        ease = (try? c.decodeIfPresent(Double.self, forKey: .ease)) ?? 2.5
        intervalDays = (try? c.decodeIfPresent(Int.self, forKey: .intervalDays)) ?? 0
        repetitions = (try? c.decodeIfPresent(Int.self, forKey: .repetitions)) ?? 0
        lapses = (try? c.decodeIfPresent(Int.self, forKey: .lapses)) ?? 0
        // Older cards used repetitions as the only evidence of a collected sticker.
        correctCount = (try? c.decodeIfPresent(Int.self, forKey: .correctCount)) ?? (repetitions > 0 ? 1 : 0)
        due = (try? c.decodeIfPresent(Date.self, forKey: .due)) ?? Date()
        lastReviewed = try? c.decodeIfPresent(Date.self, forKey: .lastReviewed)
    }

    static func new(id: String, now: Date = .now) -> CardState { CardState(id: id, due: now) }

    /// A sticker in the Language Passport.
    var isCollected: Bool { correctCount > 0 || repetitions > 0 }
}

enum SM2 {
    /// Widget answers are binary, so quality is 4 (correct) or 1 (wrong).
    static let correctQuality = 4
    static let wrongQuality = 1
    /// Missed cards come back within the day instead of waiting for tomorrow.
    static let relearnDelay: TimeInterval = 60 * 60
    private static let maximumIntervalDays = 36_500

    static func review(_ card: inout CardState, correct: Bool, now: Date = .now,
                       calendar: Calendar = .current) {
        let q = Double(correct ? correctQuality : wrongQuality)
        card.ease = card.ease.isFinite ? min(5, max(1.3, card.ease)) : 2.5

        if correct {
            switch card.repetitions {
            case 0: card.intervalDays = 1
            case 1: card.intervalDays = 6
            default:
                let interval = (Double(card.intervalDays) * card.ease).rounded()
                card.intervalDays = Int(min(Double(maximumIntervalDays), max(1, interval)))
            }
            card.repetitions = SharedState.add(1, to: card.repetitions)
            card.correctCount = SharedState.add(1, to: card.correctCount)
            card.due = calendar.date(byAdding: .day, value: card.intervalDays, to: now) ?? now
        } else {
            card.repetitions = 0
            card.intervalDays = 1
            card.lapses = SharedState.add(1, to: card.lapses)
            card.due = now.addingTimeInterval(relearnDelay)
        }

        // Ease factor update (SM-2), floored at 1.3
        card.ease = max(1.3, card.ease + (0.1 - (5 - q) * (0.08 + (5 - q) * 0.02)))
        card.lastReviewed = now
    }
}
