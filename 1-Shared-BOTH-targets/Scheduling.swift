//  Scheduling.swift
//  Ask slots (free: 3/day, Pro: custom interval), contextual question picking
//  with SM-2, and the blob's mood from how long you've ignored it.
//  Target membership: App + Widget.

import Foundation
import WidgetKit

// MARK: - Slots

struct Slot: Equatable {
    let id: String
    let start: Date
    let end: Date

    /// Older IDs used the device calendar. A dated answer is authoritative even
    /// after a calendar change. Pending link activity can have only the old ID.
    func alreadyAnswered(_ previous: String?, feedback: Feedback?, calendar: Calendar = .current) -> Bool {
        guard let previous else { return false }
        if previous.hasPrefix("g:") { return previous >= id }
        if let feedback, feedback.slotID == previous { return feedback.answeredAt >= start }

        // Without a timestamp, compare the minute only if the old date represents
        // this local day in one of the calendars supported by the device.
        guard previous.count == 13, previous.dropLast(4).last == "-" else { return false }
        let calendars: [Calendar.Identifier] = [
            .gregorian, .buddhist, .chinese, .coptic, .ethiopicAmeteMihret, .ethiopicAmeteAlem,
            .hebrew, .indian, .islamic, .islamicCivil, .islamicTabular, .islamicUmmAlQura,
            .japanese, .persian, .republicOfChina
        ]
        guard previous.suffix(4) >= id.suffix(4) else { return false }
        return calendars.contains { identifier in
            var legacy = Calendar(identifier: identifier)
            legacy.timeZone = calendar.timeZone
            let c = legacy.dateComponents([.year, .month, .day], from: start)
            return previous.hasPrefix(String(format: "%04d%02d%02d-", c.year ?? 0, c.month ?? 0, c.day ?? 0))
        }
    }

    var answerWindowID: String {
        "\(start.timeIntervalSinceReferenceDate):\(end.timeIntervalSinceReferenceDate)"
    }
}

enum SlotScheduler {
    /// Free tier: morning / midday / evening.
    static let freeStartHours = [8, 13, 19]

    static func slots(on day: Date, state: SharedState, isPro: Bool,
                      calendar: Calendar = .current) -> [Slot] {
        // Preserve local wall time and DST while keeping slot identity calendar-independent.
        var local = Calendar(identifier: .gregorian)
        local.timeZone = calendar.timeZone
        let calendar = local
        let dayStart = calendar.startOfDay(for: day)
        let c = calendar.dateComponents([.year, .month, .day], from: dayStart)

        var starts: [Int]
        let hardEnd: Int
        if isPro {
            let interval = min(1440, max(15, state.askIntervalMinutes))
            hardEnd = min(24, max(0, state.activeEndHour)) * 60
            starts = []
            var m = min(23, max(0, state.activeStartHour)) * 60
            while m < hardEnd { starts.append(m); m += interval }
        } else {
            starts = freeStartHours.map { $0 * 60 }
            hardEnd = 24 * 60
        }

        func date(_ minutes: Int) -> Date? {
            // A midnight clock jump can make dayStart 01:00. Adding a day would preserve that hour.
            if minutes == 1440 { return calendar.dateInterval(of: .day, for: dayStart)?.end }
            guard minutes >= 0 && minutes < 1440 else { return nil }
            let target = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0,
                                       of: dayStart, matchingPolicy: .strict, repeatedTimePolicy: .first)
            return target.flatMap { calendar.isDate($0, inSameDayAs: dayStart) ? $0 : nil }
        }
        let timedStarts = starts.compactMap { minute in date(minute).map { (minute, $0) } }
        let end = date(hardEnd) ?? calendar.date(bySettingHour: hardEnd / 60, minute: hardEnd % 60,
                                                 second: 0, of: dayStart, matchingPolicy: .nextTime)
        return timedStarts.enumerated().compactMap { i, entry in
            let (minute, start) = entry
            guard let stop = i + 1 < timedStarts.count ? timedStarts[i + 1].1 : end, stop > start else { return nil }
            let id = String(format: "g:%04d%02d%02d-%04d", c.year ?? 0, c.month ?? 0, c.day ?? 0, minute)
            return Slot(id: id, start: start, end: stop)
        }
    }

    static func current(at date: Date, state: SharedState, isPro: Bool) -> Slot? {
        slots(on: date, state: state, isPro: isPro).first { $0.start <= date && date < $0.end }
    }

    static func nextStart(after date: Date, state: SharedState, isPro: Bool,
                          calendar: Calendar = .current) -> Date? {
        for offset in 0...2 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: date) else { continue }
            if let next = slots(on: day, state: state, isPro: isPro, calendar: calendar).first(where: { $0.start > date }) {
                return next.start
            }
        }
        return nil
    }

    /// Unique chronological slot boundaries in (date, date + window].
    static func boundaries(after date: Date, within window: TimeInterval,
                           state: SharedState, isPro: Bool,
                           calendar: Calendar = .current) -> [Date] {
        guard window.isFinite, window > 0 else { return [] }
        let limit = date.addingTimeInterval(window)
        var day = calendar.startOfDay(for: date)
        var boundaries = Set<Date>()
        while day <= limit {
            for slot in slots(on: day, state: state, isPro: isPro, calendar: calendar) {
                for instant in [slot.start, slot.end] where instant > date && instant <= limit {
                    boundaries.insert(instant)
                }
            }
            guard let next = calendar.dateInterval(of: .day, for: day)?.end, next > day else { break }
            day = next
        }
        return boundaries.sorted()
    }
}

// MARK: - Questions

struct Question: Equatable {
    let slotID: String
    let cardID: String
    let prompt: String
    let reading: String?
    let choices: [String]
    let correctIndex: Int
    let isNew: Bool

    var id: String {
        let fields = [slotID, cardID, String(correctIndex)] + choices
        return String(StableHash.fnv1a(fields.map { "\($0.utf8.count):\($0)" }.joined()), radix: 16)
    }
}

enum QuestionEngine {
    /// Pure and deterministic for (slot, state): rebuilding the timeline never reshuffles a question.
    static func question(slot: Slot, language: AppLanguage, state: SharedState) -> Question? {
        let pool = VocabLibrary.shared.entries(for: language)
        guard pool.count >= 3 else { return nil }

        let now = slot.start
        let context = TimeContext(date: now).rawValue
        var rng = SeededRNG(seed: StableHash.fnv1a(slot.id))

        func fits(_ e: VocabEntry) -> Bool { e.contexts.contains(context) || e.contexts.contains("any") }
        func isDue(_ e: VocabEntry) -> Bool { (state.cards[e.id]?.due ?? .distantFuture) <= now }
        func isNew(_ e: VocabEntry) -> Bool { state.cards[e.id] == nil }
        func dueDate(_ e: VocabEntry) -> Date { state.cards[e.id]?.due ?? .distantPast }

        // Priority: due & in-context, new & in-context, any due, any new, soonest-due.
        let buckets: [[VocabEntry]] = [
            pool.filter { isDue($0) && fits($0) },
            pool.filter { isNew($0) && fits($0) },
            pool.filter { isDue($0) },
            pool.filter { isNew($0) },
            pool,
        ]
        guard let bucket = buckets.first(where: { !$0.isEmpty }) else { return nil }
        let sorted = bucket.sorted { (dueDate($0), $0.id) < (dueDate($1), $1.id) }
        let target = sorted[Int.random(in: 0..<min(3, sorted.count), using: &rng)]

        // Two distractors, preferring the same category.
        let others = pool.filter { $0.id != target.id && $0.meaning != target.meaning }
        let sameCategory = others.filter { $0.category == target.category }.shuffled(using: &rng)
        let rest = others.filter { $0.category != target.category }.shuffled(using: &rng)
        let distractors = Array((sameCategory + rest).prefix(2))

        let options = ([target] + distractors).shuffled(using: &rng)
        guard let correct = options.firstIndex(of: target) else { return nil }

        return Question(slotID: slot.id, cardID: target.id, prompt: target.text,
                        reading: target.reading, choices: options.map(\.meaning),
                        correctIndex: correct, isNew: isNew(target))
    }
}

// MARK: - Mood (Tamagotchi stakes)

enum MoodResolver {
    static func hoursSinceCare(_ state: SharedState, at date: Date) -> Double {
        let ref = state.lastAnsweredAt ?? state.createdAt
        return max(0, date.timeIntervalSince(ref) / 3600)
    }

    static func mood(_ state: SharedState, at date: Date) -> BlobMood {
        if let fb = state.feedback, date >= fb.answeredAt, date < fb.endsAt {
            return fb.wasCorrect ? .happy : .sad
        }
        switch hoursSinceCare(state, at: date) {
        case ..<8: return .idle
        case ..<16: return .sleepy
        default: return .sad
        }
    }

    /// 0...1, fades over 24 hours without an answer.
    static func energy(_ state: SharedState, at date: Date) -> Double {
        max(0, 1 - hoursSinceCare(state, at: date) / 24)
    }
}

// MARK: - Revive (free: 1 per week, Pro: unlimited)

enum ReviveEngine {
    static let freeCooldown: TimeInterval = 7 * 86_400

    static func canRevive(_ s: SharedState, isPro: Bool, now: Date = .now) -> Bool {
        guard MoodResolver.hoursSinceCare(s, at: now) >= 8 else { return false }
        if isPro { return true }
        guard let last = s.lastReviveAt else { return true }
        return now.timeIntervalSince(last) >= freeCooldown
    }

    static func nextFreeRevive(_ s: SharedState) -> Date? {
        s.lastReviveAt?.addingTimeInterval(freeCooldown)
    }

    static func revive(now: Date = .now) {
        SharedStore.mutate {
            $0.lastAnsweredAt = now
            $0.lastReviveAt = now
            $0.feedback = nil
        }
        WidgetRefresh.request()
    }
}

// MARK: - Mood of the shared (Together) blob

extension MoodResolver {
    static func hoursSinceCare(_ t: TogetherState, at date: Date) -> Double {
        max(0, date.timeIntervalSince(t.lastAnsweredAt ?? t.createdAt) / 3600)
    }

    static func mood(together t: TogetherState, at date: Date) -> BlobMood {
        if let fb = t.feedback, date >= fb.answeredAt, date < fb.endsAt {
            return fb.wasCorrect ? .happy : .sad
        }
        if t.mode == .frozen || t.mode == .readOnly { return .idle }   // nothing decays while frozen
        switch hoursSinceCare(t, at: date) {
        case ..<8: return .idle
        case ..<16: return .sleepy
        default: return .sad
        }
    }

    static func energy(together t: TogetherState, at date: Date) -> Double {
        max(0, 1 - hoursSinceCare(t, at: date) / 24)
    }
}
