//  BlobWidget.swift
//  Interactive home screen widget (iOS 17+): the blob in its room asks one word, tap-to-answer
//  buttons. Each widget can show "My blob" or "Our blob" (Co-Parenting), so Pro users can stack
//  several widgets (multi-blob home screen). Widget extension only.
//
//  Needs in the widget target: Theme, BlobView, Models, SharedStore, SM2, Vocab, Scheduling,
//  AnswerIntent, RoomBackdrop, Catalog, and Resources/vocab_*.json.

import WidgetKit
import SwiftUI
import AppIntents

// MARK: - Entry

enum WidgetPhase {
    case question(Question)
    case feedback(Feedback)
    case resting(next: Date?)
    case message(String)
}

struct ShownBlob {
    let outfit: BlobOutfit
    let skinHex: UInt32
    let prop: BlobProp
    let streak: Int
    let mood: BlobMood
    let energy: Double
}

struct BlobEntry: TimelineEntry {
    let date: Date
    let theme: WidgetTheme
    let choice: BlobChoice
    let state: SharedState
    let isPro: Bool
    let phase: WidgetPhase

    var shown: ShownBlob {
        switch choice {
        case .mine:
            return ShownBlob(outfit: Catalog.effectiveOutfit(state, isPro: isPro), skinHex: state.skinHex,
                             prop: state.prop, streak: state.streak,
                             mood: MoodResolver.mood(state, at: date),
                             energy: MoodResolver.energy(state, at: date))
        case .together, .second, .keptCopy:
            guard let t = state.slotState(choice),
                  choice != .second || isPro,
                  choice != .together || t.isPlayable(at: date) else {
                return ShownBlob(outfit: .none, skinHex: state.skinHex, prop: .none, streak: 0, mood: .idle, energy: 1)
            }
            return ShownBlob(outfit: t.outfit.isVIP && !isPro ? .none : t.outfit, skinHex: t.skinHex,
                             prop: .none, streak: t.streak,
                             mood: MoodResolver.mood(together: t, at: date),
                             energy: MoodResolver.energy(together: t, at: date))
        }
    }
}

// MARK: - Timeline

enum TimelineBuilder {
    private struct Context {
        let language: AppLanguage?
        let answeredSlotID: String?
        let feedback: Feedback?
        let careReference: Date
        let playable: Bool
        let note: String?
    }

    private static func context(_ s: SharedState, _ choice: BlobChoice, isPro: Bool, at date: Date) -> Context {
        switch choice {
        case .mine:
            return Context(language: s.language, answeredSlotID: s.answeredSlotID, feedback: s.feedback,
                           careReference: s.lastAnsweredAt ?? s.createdAt, playable: true, note: nil)
        case .together, .second, .keptCopy:
            guard let t = s.slotState(choice) else {
                let hint = choice == .together ? "Co-parent a blob in the app first."
                                               : "Add a second blob in Settings (Blobo Pro)."
                return Context(language: nil, answeredSlotID: nil, feedback: nil, careReference: s.createdAt,
                               playable: false, note: hint)
            }
            let proOK = choice != .second || isPro
            return Context(language: t.language, answeredSlotID: t.answeredSlotID, feedback: t.feedback,
                           careReference: t.lastAnsweredAt ?? t.createdAt, playable: t.isPlayable(at: date) && proOK,
                           note: proOK ? t.note : "Blobo Pro is needed for a second blob.")
        }
    }

    static func phase(at date: Date, state: SharedState, isPro: Bool, choice: BlobChoice) -> WidgetPhase {
        let c = context(state, choice, isPro: isPro, at: date)
        guard let language = c.language else {
            return .message(choice == .mine ? "Open Blobo to adopt me!" : (c.note ?? "Open Blobo to set this blob up."))
        }
        if !c.playable { return .message(c.note ?? "Ask your friend to renew Blobo Pro.") }
        if let fb = c.feedback, date >= fb.answeredAt, date < fb.endsAt { return .feedback(fb) }

        guard let slot = SlotScheduler.current(at: date, state: state, isPro: isPro) else {
            return .resting(next: SlotScheduler.nextStart(after: date, state: state, isPro: isPro))
        }
        if c.answeredSlotID.map({ $0 >= slot.id }) == true {
            return .resting(next: SlotScheduler.nextStart(after: date, state: state, isPro: isPro))
        }
        guard let q = QuestionEngine.question(slot: slot, language: language, state: state) else {
            return .resting(next: nil)
        }
        return .question(q)
    }

    static func entries(now: Date, theme: WidgetTheme, choice: BlobChoice, proUntil: Date?) -> [BlobEntry] {
        let (state, health) = SharedStore.snapshot()
        if health != .ready {
            return [BlobEntry(date: now, theme: theme, choice: choice, state: state, isPro: false,
                              phase: .message("Open Blobo to check your saved progress."))]
        }
        let isPro = proUntil.map { now < $0 } ?? false
        let c = context(state, choice, isPro: isPro, at: now)

        var dates: Set<Date> = [now]
        if let fb = c.feedback, fb.endsAt > now { dates.insert(fb.endsAt) }
        SlotScheduler.boundaries(after: now, within: 24 * 3600, state: state, isPro: isPro)
            .forEach { dates.insert($0) }
        for hours in [8.0, 16.0] {   // mood decay checkpoints
            let d = c.careReference.addingTimeInterval(hours * 3600)
            if d > now { dates.insert(d) }
        }

        var checkpoints = Set(dates.sorted().prefix(16))
        if let expiry = proUntil, expiry > now, expiry <= now.addingTimeInterval(86_400) {
            checkpoints.insert(expiry)
            SlotScheduler.boundaries(after: expiry, within: now.addingTimeInterval(86_400).timeIntervalSince(expiry),
                                     state: state, isPro: false).forEach { checkpoints.insert($0) }
        }
        if let expiry = state.slotState(choice)?.accessUntil,
           expiry > now, expiry <= now.addingTimeInterval(86_400) { checkpoints.insert(expiry) }
        var displayState = state
        displayState.cards.removeAll()
        return checkpoints.sorted().prefix(16).map { date in
            let proAtDate = proUntil.map { date < $0 } ?? false
            return BlobEntry(date: date, theme: theme, choice: choice, state: displayState, isPro: proAtDate,
                             phase: phase(at: date, state: state, isPro: proAtDate, choice: choice))
        }
    }

    static func placeholder() -> BlobEntry {
        var s = SharedState()
        s.language = .french
        s.outfit = .frenchBeret
        s.streak = 3
        s.coins = 45
        let q = Question(slotID: "preview", cardID: "fr_cafe", prompt: "le café", reading: nil,
                         choices: ["coffee", "bread", "milk"], correctIndex: 0, isNew: false)
        return BlobEntry(date: .now, theme: .pastel, choice: .mine, state: s, isPro: false, phase: .question(q))
    }
}

// MARK: - Provider

struct BlobProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> BlobEntry { TimelineBuilder.placeholder() }

    func snapshot(for configuration: BlobWidgetConfigIntent, in context: Context) async -> BlobEntry {
        if context.isPreview { return TimelineBuilder.placeholder() }
        let expiry = await WidgetPurchaseAccess.validUntil()
        return TimelineBuilder.entries(now: .now, theme: configuration.theme, choice: configuration.blob, proUntil: expiry).first
            ?? TimelineBuilder.placeholder()
    }

    func timeline(for configuration: BlobWidgetConfigIntent, in context: Context) async -> Timeline<BlobEntry> {
        let expiry = await WidgetPurchaseAccess.validUntil()
        let now = Date.now
        let entries = TimelineBuilder.entries(now: now, theme: configuration.theme, choice: configuration.blob, proUntil: expiry)
        let nextRequest = max(entries.last?.date ?? now, now.addingTimeInterval(15 * 60))
        return Timeline(entries: entries, policy: .after(nextRequest))
    }
}

// MARK: - Theme palette (Light / Dark / Pastel Aesthetic)

struct WidgetPalette {
    let wallTop: Color, wallBottom: Color, floor: Color
    let bubble: Color, bubbleInk: Color
    let buttons: [Color], buttonInk: Color
    let wallInk: Color
    let dark: Bool

    init(theme: WidgetTheme, time: TimeOfDay) {
        let P = Theme.Palette.self
        switch theme {
        case .light:
            wallTop = P.oat; wallBottom = P.cream; floor = Color(hex: 0xEADFCB)
            bubble = P.cream.opacity(0.95); bubbleInk = P.espresso
            buttons = [P.sage]; buttonInk = P.espresso
            wallInk = P.espresso; dark = false
        case .dark:
            wallTop = Color(hex: 0x2E2824); wallBottom = Color(hex: 0x1F1A17); floor = Color(hex: 0x2A2320)
            bubble = Color(hex: 0x3A312D); bubbleInk = P.oat
            buttons = [Color(hex: 0x5A4E46)]; buttonInk = P.oat
            wallInk = P.oat; dark = true
        case .pastel:
            switch time {
            case .morning:   wallTop = Color(hex: 0xFBEFD2); wallBottom = Color(hex: 0xFAF3E6); floor = Color(hex: 0xEBDCC0)
            case .afternoon: wallTop = Color(hex: 0xF8EDE0); wallBottom = Color(hex: 0xF3E4D2); floor = Color(hex: 0xE6D5BC)
            case .sunset:    wallTop = Color(hex: 0xF8D9CC); wallBottom = Color(hex: 0xF2C9BA); floor = Color(hex: 0xE2BFAE)
            case .night:     wallTop = Color(hex: 0x4A4880); wallBottom = Color(hex: 0x2E2C5A); floor = Color(hex: 0x23214A)
            }
            bubble = P.cream.opacity(0.92); bubbleInk = P.espresso
            buttons = [P.sage, P.butter, P.sky]; buttonInk = P.espresso
            wallInk = time == .night ? P.oat : P.espresso
            dark = (time == .night)
        }
    }
}

// MARK: - View

struct BlobWidgetView: View {
    let entry: BlobEntry
    @Environment(\.widgetFamily) private var family

    private var time: TimeOfDay { TimeOfDay(date: entry.date) }
    private var palette: WidgetPalette { WidgetPalette(theme: entry.theme, time: time) }
    private var isLarge: Bool { family == .systemLarge }
    private var isSmall: Bool { family == .systemSmall }
    private var room: RoomTheme { Catalog.effectiveRoom(entry.state, isPro: entry.isPro) }

    var body: some View {
        Group {
            switch family {
            case .systemLarge: largeLayout
            case .systemSmall: smallLayout
            default: mediumLayout
            }
        }
        .containerBackground(for: .widget) {
            RoomBackdrop(time: time, wallTop: palette.wallTop, wallBottom: palette.wallBottom,
                         floorColor: palette.floor, dark: palette.dark, theme: room,
                         rugCenterX: isLarge ? 0.5 : (isSmall ? 0.3 : 0.19))
        }
    }

    // MARK: Layouts

    private var mediumLayout: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(spacing: 2) {
                blob.frame(width: 104, height: 104)
                stats
            }
            .frame(width: 110)
            VStack(spacing: 5) {
                bubble
                controls(buttonHeight: 25)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var largeLayout: some View {
        VStack(spacing: 10) {
            HStack { stats; Spacer() }
            blob.frame(height: 170)
            bubble
            controls(buttonHeight: 42)
            Spacer(minLength: 0)
        }
        .padding(16)
    }

    private var smallLayout: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                blob.frame(width: 58, height: 58)
                bubble
            }
            controls(buttonHeight: 24, limit: 2)
            Spacer(minLength: 0)
        }
        .padding(10)
    }

    // MARK: Pieces

    private var blob: some View {
        let s = entry.shown
        return BlobFigure(mood: s.mood, outfit: s.outfit, skin: Color(hex: s.skinHex),
                          lighting: time, floatPhase: 0.55, prop: s.prop)
    }

    private var stats: some View {
        let s = entry.shown
        return HStack(spacing: 8) {
            Label("\(s.streak)", systemImage: "flame.fill")
                .foregroundStyle(Color(hex: 0xE8833A))
            Label("\(entry.state.coins)", systemImage: "star.circle.fill")
                .foregroundStyle(Theme.Palette.honey)
            Capsule().fill(palette.wallInk.opacity(0.15))
                .frame(width: 26, height: 5)
                .overlay(alignment: .leading) {
                    Capsule().fill(Theme.Palette.blush).frame(width: 26 * s.energy, height: 5)
                }
        }
        .font(.system(size: isLarge ? 14 : 11, weight: .bold, design: .rounded))
        .labelStyle(.titleAndIcon)
    }

    private var bubble: some View {
        VStack(spacing: 1) { bubbleText }
            .foregroundStyle(palette.bubbleInk)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, isLarge ? 10 : 5)
            .padding(.horizontal, 8)
            .background(palette.bubble, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private var bubbleText: some View {
        let big: CGFloat = isLarge ? 30 : (isSmall ? 15 : 19)
        let small: CGFloat = isLarge ? 14 : (isSmall ? 9 : 11)
        switch entry.phase {
        case .question(let q):
            Text(q.prompt)
                .font(.system(size: big, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.6)
            if let reading = q.reading {
                Text(reading).font(.system(size: small, weight: .medium)).opacity(0.7)
            }
        case .feedback(let fb):
            Text(fb.wasCorrect ? "Yes! +\(fb.coinsEarned)" : "Not quite…")
                .font(.system(size: big * 0.85, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.6)
            Text("\(fb.prompt) = \(fb.meaning)")
                .font(.system(size: small, weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.7)
        case .resting(let next):
            Text("All caught up!")
                .font(.system(size: big * 0.8, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.6)
            if let next {
                Text("Next word at \(next, style: .time)").font(.system(size: small, weight: .medium))
            }
        case .message(let text):
            Text(text)
                .font(.system(size: big * 0.62, weight: .bold, design: .rounded))
                .lineLimit(3).minimumScaleFactor(0.7)
        }
    }

    @ViewBuilder
    private func controls(buttonHeight: CGFloat, limit: Int? = nil) -> some View {
        if case .question(let q) = entry.phase {
            let shown = shownChoices(q, limit: limit)
            VStack(spacing: isLarge ? 8 : 4) {
                ForEach(shown, id: \.0) { index, choice in
                    Button(intent: AnswerQuestionIntent(questionID: q.id, slotID: q.slotID,
                                                        windowID: SlotScheduler.current(at: entry.date, state: entry.state, isPro: entry.isPro)?.answerWindowID ?? "",
                                                        generation: AnswerEngine.generation(for: entry.choice, state: entry.state),
                                                        choice: index,
                                                        blob: entry.choice)) {
                        Text(choice)
                            .font(.system(size: isLarge ? 17 : 12, weight: .bold, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .foregroundStyle(palette.buttonInk)
                            .frame(maxWidth: .infinity)
                            .frame(height: buttonHeight)
                            .background(palette.buttons[index % palette.buttons.count], in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.45), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// Small widget shows the correct answer plus one distractor (order stable per question).
    private func shownChoices(_ q: Question, limit: Int?) -> [(Int, String)] {
        var indices = Array(q.choices.indices)
        if let limit, limit < indices.count {
            let other = (q.correctIndex + 1) % q.choices.count
            indices = [q.correctIndex, other]
            if StableHash.fnv1a(q.slotID) % 2 == 0 { indices.reverse() }
        }
        return indices.map { ($0, q.choices[$0]) }
    }
}

// MARK: - Widget + bundle

struct BlobWidget: Widget {
    static let kind = SharedConfig.widgetKind

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: Self.kind, intent: BlobWidgetConfigIntent.self,
                               provider: BlobProvider()) { entry in
            BlobWidgetView(entry: entry)
        }
        .configurationDisplayName("Blobo Widget")
        .description("Your blob asks you a word. Tap an answer. Add more widgets for more blobs.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

@main
struct BlobWidgetBundle: WidgetBundle {
    var body: some Widget { BlobWidget() }
}

#Preview(as: .systemMedium) {
    BlobWidget()
} timeline: {
    TimelineBuilder.placeholder()
}
