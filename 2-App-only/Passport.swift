//  Passport.swift
//  Language Passport: a sticker book of every word you've answered correctly, grouped by theme
//  (Café, Travel, Slang, Nighttime), plus the optional 60-second "Speed Feed" tap game for bonus coins.
//  No grammar courses, no public leaderboards.
//  Target membership: App only (the pure logic could be shared if needed).

import SwiftUI
import WidgetKit

// MARK: - Logic (pure, tested)

enum PassportTheme: String, CaseIterable, Identifiable {
    case cafe = "Café", travel = "Travel", slang = "Slang", nighttime = "Nighttime"
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .cafe: "cup.and.saucer.fill"
        case .travel: "airplane"
        case .slang: "bubble.left.and.bubble.right.fill"
        case .nighttime: "moon.stars.fill"
        }
    }

    var color: Color {
        switch self {
        case .cafe: Theme.Palette.butter
        case .travel: Theme.Palette.sky
        case .slang: Theme.Palette.rose
        case .nighttime: Color(hex: 0xC9B8E8)
        }
    }

    /// Bundled words don't carry a theme field, so it's derived from category + time-of-day tags.
    /// (Real slang words are a content task; today Slang holds greetings, feelings and animals.)
    static func theme(for e: VocabEntry) -> PassportTheme {
        if e.contexts == ["night"] { return .nighttime }
        switch e.category {
        case "food", "drink": return .cafe
        case "place", "action", "object", "nature", "time": return .travel
        default: return .slang
        }
    }
}

struct PassportGroup: Identifiable {
    let theme: PassportTheme
    let entries: [VocabEntry]
    let collected: Int
    var id: String { theme.id }
}

enum Passport {
    static func languages(in state: SharedState) -> [AppLanguage] {
        var result: [AppLanguage] = []
        for language in [state.language, state.second?.language, state.together?.language, state.keptCopy?.language] {
            if let language, !result.contains(language) { result.append(language) }
        }
        return result
    }

    static func selection(_ preferred: AppLanguage?, in state: SharedState) -> AppLanguage? {
        let available = languages(in: state)
        if let preferred, available.contains(preferred) { return preferred }
        return available.first
    }

    static func isCollected(_ id: String, state: SharedState) -> Bool {
        state.cards[id]?.isCollected ?? false
    }

    static func groups(language: AppLanguage, state: SharedState) -> [PassportGroup] {
        let entries = VocabLibrary.shared.entries(for: language)
        return PassportTheme.allCases.compactMap { theme in
            let list = entries.filter { PassportTheme.theme(for: $0) == theme }
            guard !list.isEmpty else { return nil }
            return PassportGroup(theme: theme, entries: list,
                                 collected: list.filter { isCollected($0.id, state: state) }.count)
        }
    }

    static func progress(language: AppLanguage, state: SharedState) -> (collected: Int, total: Int) {
        let entries = VocabLibrary.shared.entries(for: language)
        return (entries.filter { isCollected($0.id, state: state) }.count, entries.count)
    }
}

struct SpeedFeedRound {
    private let deadline: ContinuousClock.Instant
    var question: Question?

    init(start: ContinuousClock.Instant = .now) {
        deadline = start.advanced(by: .seconds(SpeedFeedEngine.duration))
    }

    func remaining(at now: ContinuousClock.Instant = .now) -> TimeInterval {
        let delta = now.duration(to: deadline).components
        return max(0, Double(delta.seconds) + Double(delta.attoseconds) / 1e18)
    }

    mutating func accept(_ index: Int, for displayed: Question, at now: ContinuousClock.Instant = .now) -> Bool {
        guard now < deadline, question == displayed, displayed.choices.indices.contains(index) else { return false }
        question = nil
        return true
    }
}

enum SpeedFeedEngine {
    static let duration: TimeInterval = 60
    static let maxCoinsPerRun = 15
    static let rewardedPlaysPerDay = 3

    static func reward(score: Int, isPro: Bool, playsToday: Int) -> Int {
        guard playsToday < rewardedPlaysPerDay else { return 0 }
        return min(max(score, 0), maxCoinsPerRun) * (isPro ? 2 : 1)
    }

    /// Records a finished run and returns the bonus coins.
    @discardableResult
    static func finish(score: Int, isPro: Bool, now: Date = .now, calendar: Calendar = .current) -> Int {
        var earned = 0
        guard SharedStore.mutate({ s in
            let today = s.beginRewardDay(at: now, previous: s.speedFeedDay, calendar: calendar)
            let lastRewardDay = s.speedFeedDay ?? .distantPast
            guard today >= lastRewardDay else { return }
            if today > lastRewardDay { s.speedFeedDay = today; s.speedFeedPlaysToday = 0 }
            earned = reward(score: score, isPro: isPro, playsToday: s.speedFeedPlaysToday)
            s.speedFeedPlaysToday = SharedState.add(1, to: s.speedFeedPlaysToday)
            s.earn(earned)
        }) != nil else { return 0 }
        WidgetRefresh.request()
        return earned
    }
}

// MARK: - Passport tab

struct PassportView: View {
    @Environment(StoreManager.self) private var store
    @State private var state = SharedStore.load()
    @State private var language: AppLanguage?
    @State private var practiceLanguage: AppLanguage?
    @State private var speedLanguage: AppLanguage?
    private let time = TimeOfDay()

    private var languages: [AppLanguage] { Passport.languages(in: state) }
    private var current: AppLanguage? { Passport.selection(language, in: state) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if languages.count > 1 {
                        Picker("Language", selection: Binding(get: { current ?? .french }, set: { language = $0 })) {
                            ForEach(languages) { Text($0.displayName).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    if let current { header(current) }
                    HStack(spacing: 10) {
                        Button { practiceLanguage = current } label: {
                            Label("Practice", systemImage: "bolt.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PillButtonStyle(fill: Theme.Palette.sage))
                        Button { speedLanguage = current } label: {
                            Label("Speed Feed", systemImage: "timer").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PillButtonStyle(fill: Theme.Palette.honey))
                    }
                    if let current {
                        ForEach(Passport.groups(language: current, state: state)) { group in
                            groupSection(group, language: current)
                        }
                    }
                }
                .padding()
            }
            .background(Theme.Palette.oat)
            .foregroundStyle(Theme.Palette.espresso)
            .navigationTitle("Passport")
            .onAppear { state = SharedStore.load() }
            .sheet(item: $practiceLanguage, onDismiss: { state = SharedStore.load() }) { PracticeView(language: $0) }
            .fullScreenCover(item: $speedLanguage, onDismiss: { state = SharedStore.load() }) { SpeedFeedView(language: $0) }
        }
    }

    private func header(_ language: AppLanguage) -> some View {
        let p = Passport.progress(language: language, state: state)
        return HStack(spacing: 14) {
            ZStack {
                Circle().stroke(Theme.Palette.espresso.opacity(0.1), lineWidth: 8)
                Circle().trim(from: 0, to: p.total == 0 ? 0 : CGFloat(p.collected) / CGFloat(p.total))
                    .stroke(Theme.Palette.sage, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(p.collected)").font(Theme.Typography.title)
            }
            .frame(width: 70, height: 70)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(language.displayName) passport").font(Theme.Typography.title)
                Text("\(p.collected) of \(p.total) words collected").font(Theme.Typography.caption)
            }
            Spacer()
        }
        .cardStyle()
    }

    private func groupSection(_ group: PassportGroup, language: AppLanguage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("\(group.theme.rawValue)  \(group.collected)/\(group.entries.count)",
                  systemImage: group.theme.symbol)
                .font(Theme.Typography.bubble)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 10)], spacing: 10) {
                ForEach(group.entries) { sticker($0, group.theme, language) }
            }
        }
    }

    @ViewBuilder
    private func sticker(_ e: VocabEntry, _ theme: PassportTheme, _ language: AppLanguage) -> some View {
        let got = Passport.isCollected(e.id, state: state)
        let tilt = Double(StableHash.fnv1a(e.id) % 7) - 3
        Button {
            if got, store.isPro { Speaker.shared.speak(e.text, language: language) }
        } label: {
            VStack(spacing: 2) {
                if got {
                    Text(e.text).font(.system(.headline, design: .rounded, weight: .bold))
                        .lineLimit(1).minimumScaleFactor(0.6)
                    if let r = e.reading { Text(r).font(Theme.Typography.fine).opacity(0.6) }
                    Text(e.meaning).font(Theme.Typography.caption).lineLimit(1).minimumScaleFactor(0.7)
                } else {
                    Text("?").font(Theme.Typography.title).opacity(0.35)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .padding(6)
            .background(got ? theme.color : Color.clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.Palette.espresso.opacity(got ? 0.1 : 0.25),
                              style: StrokeStyle(lineWidth: 1.5, dash: got ? [] : [5, 4])))
            .shadow(color: .black.opacity(got ? 0.08 : 0), radius: 3, y: 2)
            .rotationEffect(.degrees(got ? tilt : 0))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(got ? "\(e.text), \(e.meaning)" : "Locked word")
    }
}

// MARK: - 60-second Speed Feed

struct SpeedFeedView: View {
    let language: AppLanguage
    private enum Phase { case ready, running, done(score: Int, coins: Int) }

    @Environment(StoreManager.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var state = SharedStore.load()
    @State private var phase: Phase = .ready
    @State private var remaining = SpeedFeedEngine.duration
    @State private var score = 0
    @State private var round = SpeedFeedRound()
    @State private var counter = 0
    @State private var mood: BlobMood = .idle
    private let time = TimeOfDay()
    private let ticker = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            RoomBackdrop.pastel(time: time, theme: Catalog.effectiveRoom(state, isPro: store.isPro))
                .ignoresSafeArea()
            VStack(spacing: 14) {
                HStack {
                    Text("Score \(score)").font(Theme.Typography.title)
                    Spacer()
                    Text("\(Int(ceil(remaining)))s").font(Theme.Typography.title).monospacedDigit()
                    Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                        .accessibilityLabel("Close")
                }
                .padding(12)
                .background(.ultraThinMaterial, in: Capsule())

                BlobView(mood: mood, outfit: Catalog.effectiveOutfit(state, isPro: store.isPro),
                         skin: Color(hex: state.skinHex), lighting: time, prop: state.prop)
                    .frame(height: 140)

                switch phase {
                case .ready: readyCard
                case .running: if let question = round.question { questionCard(question) }
                case .done(let score, let coins): doneCard(score: score, coins: coins)
                }
                Spacer(minLength: 0)
            }
            .padding(20)
        }
        .foregroundStyle(Theme.Palette.espresso)
        .onReceive(ticker) { _ in tick() }
    }

    private var playsLeft: Int { max(0, SpeedFeedEngine.rewardedPlaysPerDay - todaysPlays) }
    private var todaysPlays: Int {
        let today = state.rewardDay(at: .now, previous: state.speedFeedDay, calendar: .current)
        let lastRewardDay = state.speedFeedDay ?? .distantPast
        if lastRewardDay > today { return SpeedFeedEngine.rewardedPlaysPerDay }
        return lastRewardDay == today ? state.speedFeedPlaysToday : 0
    }

    private var readyCard: some View {
        VStack(spacing: 12) {
            Text("Speed Feed").font(Theme.Typography.display)
            Text("Tap the right meaning as fast as you can for 60 seconds. Each right answer is a point, and points become bonus coins (up to \(SpeedFeedEngine.maxCoinsPerRun)).")
                .font(Theme.Typography.vocab).multilineTextAlignment(.center)
            Text(playsLeft > 0 ? "\(playsLeft) coin run\(playsLeft == 1 ? "" : "s") left today"
                               : "Coin runs are used up today. You can still play for fun!")
                .font(Theme.Typography.caption)
            Button("Start") { start() }.buttonStyle(PillButtonStyle(fill: Theme.Palette.honey))
        }
        .cardStyle()
    }

    private func questionCard(_ q: Question) -> some View {
        VStack(spacing: 12) {
            Text(q.prompt).font(.system(size: 34, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.5)
            ForEach(Array(q.choices.enumerated()), id: \.offset) { index, choice in
                Button { answer(index, q) } label: {
                    Text(choice).font(Theme.Typography.button)
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(Theme.Palette.cream, in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.5)))
                }
                .buttonStyle(.plain)
            }
        }
        .cardStyle()
    }

    private func doneCard(score: Int, coins: Int) -> some View {
        VStack(spacing: 12) {
            Text("Time's up!").font(Theme.Typography.display)
            Text("\(score) right answers").font(Theme.Typography.title)
            Text(coins > 0 ? "+\(coins) bonus coins" : "No bonus coins this run").font(Theme.Typography.bubble)
            HStack {
                Button("Play again") { start() }.buttonStyle(PillButtonStyle(fill: Theme.Palette.butter))
                Button("Done") { dismiss() }.buttonStyle(PillButtonStyle(fill: Theme.Palette.cream))
            }
        }
        .cardStyle()
    }

    // MARK: Flow

    private func start() {
        state = SharedStore.load()
        score = 0
        round = SpeedFeedRound()
        remaining = SpeedFeedEngine.duration
        mood = .idle
        phase = .running
        nextQuestion()
    }

    private func tick() {
        guard case .running = phase else { return }
        remaining = round.remaining()
        if remaining <= 0 {
            remaining = 0
            let coins = SpeedFeedEngine.finish(score: score, isPro: store.isPro)
            state = SharedStore.load()
            phase = .done(score: score, coins: coins)
            if coins > 0 { Haptics.success(); SoundEngine.shared.play(.coin) }
        }
    }

    private func answer(_ index: Int, _ q: Question) {
        guard case .running = phase, round.accept(index, for: q) else { return }
        let correct = index == q.correctIndex
        AnswerEngine.submitPractice(cardID: q.cardID, isCorrect: correct, isPro: store.isPro, awardCoins: false)
        if correct {
            score += 1
            mood = .happy
            SoundEngine.shared.play(.tap)
            Haptics.squish()
        } else {
            mood = .sad
            Haptics.wrong()
        }
        state = SharedStore.load()
        nextQuestion()
    }

    private func nextQuestion() {
        counter += 1
        let now = Date()
        let slot = Slot(id: "speed-\(Int(now.timeIntervalSince1970 * 1000))-\(counter)",
                        start: now, end: now.addingTimeInterval(60))
        round.question = QuestionEngine.question(slot: slot, language: language, state: state)
    }
}
