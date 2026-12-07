//  LivingRoomView.swift
//  Tab 1: poke the blob, drag cultural snacks to feed it, tap to hear the latest widget word,
//  Co-Parenting status + Nudge Friend, and the 3-step "Add to Home Screen" guide.
//  Sign-in is only requested lazily (Co-Parenting).
//  Target membership: App only.

import SwiftUI

private enum LivingSheet: Identifiable {
    case settings, coParenting, guide
    case paywall(PaywallTrigger)
    case signIn

    var id: String {
        switch self {
        case .settings: "settings"
        case .coParenting: "coParenting"
        case .guide: "guide"
        case .paywall(let t): "paywall-\(t)"
        case .signIn: "signin"
        }
    }
}

private struct BlobFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

struct LivingRoomView: View {
    @Environment(AppState.self) private var app
    @Environment(StoreManager.self) private var store
    @Environment(CoParentingStore.self) private var coStore
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("guideDismissed") private var guideDismissed = false

    @State private var state = SharedStore.load()
    @State private var sheet: LivingSheet?
    @State private var signedInForCoParenting: Date?
    @State private var feedMood: BlobMood?
    @State private var blobFrame: CGRect = .zero
    @State private var dragging: Snack?
    @State private var dragPoint: CGPoint = .zero
    @State private var treats = 0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            content(at: context.date)
        }
        .sheet(item: $sheet, onDismiss: {
            state = SharedStore.load()
            if let signedInForCoParenting, app.account?.signedInAt == signedInForCoParenting {
                sheet = .coParenting
            }
            signedInForCoParenting = nil
        }) { sheet in
            sheetContent(sheet)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                state = SharedStore.load()
            }
        }
        .onChange(of: app.account?.signedInAt) { _, _ in
            state = SharedStore.load()
        }
        .task { state = SharedStore.load() }
        .alert("Nudge from your friend", isPresented: Binding(get: { coStore.incomingNudge != nil },
                                                              set: { if !$0 { coStore.incomingNudge = nil } })) {
            Button("OK") {}
        } message: { Text(coStore.incomingNudge?.text ?? "") }
    }

    // MARK: Content

    private func content(at date: Date) -> some View {
        let time = TimeOfDay(date: date)
        let mood = feedMood ?? MoodResolver.mood(state, at: date)
        return ZStack {
            RoomBackdrop.pastel(time: time, theme: Catalog.effectiveRoom(state, isPro: store.isPro))
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 14) {
                    topBar
                    latestWordChip
                    SpeechBubble(text: message(for: mood))
                    BlobView(mood: mood,
                             outfit: Catalog.effectiveOutfit(state, isPro: store.isPro),
                             skin: Color(hex: state.skinHex), lighting: time, prop: state.prop)
                        .frame(height: 250)
                        .background(GeometryReader { geo in
                            Color.clear.preference(key: BlobFrameKey.self, value: geo.frame(in: .named("room")))
                        })
                    reviveButton(mood: mood, date: date)
                    snackTray
                    if app.canUseSocialFeatures {
                        CoParentStatusCard { coParentTapped() }
                    }
                    if !guideDismissed { guideCard }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .scrollDisabled(dragging != nil)

            if let dragging {
                SnackView(snack: dragging, size: 64)
                    .position(dragPoint)
                    .allowsHitTesting(false)
            }
        }
        .coordinateSpace(name: "room")
        .onPreferenceChange(BlobFrameKey.self) { blobFrame = $0 }
        .foregroundStyle(Theme.Palette.espresso)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Label("\(state.streak)", systemImage: "flame.fill").foregroundStyle(Color(hex: 0xE8833A))
            Label("\(state.coins)", systemImage: "star.circle.fill").foregroundStyle(Theme.Palette.honey)
            if store.isPro { Label("Freeze ready", systemImage: "snowflake").foregroundStyle(Theme.Palette.sky) }
            Spacer()
            Button { sheet = .paywall(.general) } label: {
                Image(systemName: store.isPro ? "sparkles" : "crown.fill")
            }
            .accessibilityLabel(store.isPro ? "Blobo Pro" : "Upgrade to Blobo Pro")
            Button { sheet = .settings } label: { Image(systemName: "gearshape.fill") }
                .accessibilityLabel("Settings")
        }
        .font(Theme.Typography.button)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.top, 8)
    }

    /// Tap to hear the latest word you answered (Pro: native on-device voice).
    @ViewBuilder
    private var latestWordChip: some View {
        if let id = state.lastWordID, let entry = VocabLibrary.shared.entryAnywhere(id: id) {
            Button {
                if store.isPro, let language = AppLanguage(vocabCode: entry.language) {
                    Speaker.shared.speak(entry.text, language: language)
                } else if !store.isPro {
                    sheet = .paywall(.general)
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: store.isPro ? "speaker.wave.2.fill" : "lock.fill")
                    Text("\(entry.text) · \(entry.meaning)").lineLimit(1)
                }
                .font(Theme.Typography.button)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Latest word \(entry.text), \(entry.meaning). \(store.isPro ? "Tap to hear it." : "Pronunciation is a Blobo Pro feature.")")
        }
    }

    private func message(for mood: BlobMood) -> String {
        switch mood {
        case .idle: treats > 0 ? "Yum! \(state.blobName) loves treats!" : "Hi! Ready for a word?"
        case .happy: "Yay! That was perfect!"
        case .sleepy: "\(state.blobName) is getting sleepy…"
        case .sad: "\(state.blobName) misses you…"
        }
    }

    @ViewBuilder
    private func reviveButton(mood: BlobMood, date: Date) -> some View {
        if mood == .sleepy || mood == .sad {
            if ReviveEngine.canRevive(state, isPro: store.isPro, now: date) {
                Button("Revive \(state.blobName)") {
                    ReviveEngine.revive()
                    Haptics.success()
                    SoundEngine.shared.play(.coin)
                    state = SharedStore.load()
                }
                .buttonStyle(PillButtonStyle(fill: Theme.Palette.blush))
            } else {
                Text("Answer a word to cheer \(state.blobName) up!")
                    .font(Theme.Typography.caption)
                    .padding(8)
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
    }

    // MARK: Feeding

    private var snackTray: some View {
        VStack(spacing: 6) {
            Text("Drag a snack to feed \(state.blobName)").font(Theme.Typography.caption)
            HStack(spacing: 18) {
                ForEach((state.language ?? .french).snacks) { snack in
                    SnackView(snack: snack)
                        .opacity(dragging == snack ? 0.3 : 1)
                        .gesture(
                            DragGesture(minimumDistance: 4, coordinateSpace: .named("room"))
                                .onChanged { value in
                                    dragging = snack
                                    dragPoint = value.location
                                }
                                .onEnded { value in
                                    if blobFrame.insetBy(dx: -24, dy: -24).contains(value.location) { feed(snack) }
                                    dragging = nil
                                }
                        )
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
        }
    }

    private func feed(_ snack: Snack) {
        treats += 1
        feedMood = .happy
        Haptics.success()
        SoundEngine.shared.play(.coin)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { feedMood = nil }
    }

    // MARK: Cards + sheets

    private var guideCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Put \(state.blobName) on your Home Screen", systemImage: "square.grid.2x2.fill")
                .font(Theme.Typography.bubble)
            Text("Your blob asks a word right on your Home Screen. It takes 3 taps.")
                .font(Theme.Typography.caption)
            HStack {
                Button("Show me how") { sheet = .guide }
                    .buttonStyle(PillButtonStyle(fill: Theme.Palette.butter))
                Button("Got it") { guideDismissed = true }.font(Theme.Typography.button)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    /// Lazy auth: sign-in appears only now. Joining a friend's invite works for free users,
    /// so the hub itself isn't Pro-gated (only hosting is).
    private func coParentTapped() {
        guard app.canUseSocialFeatures else { return }
        sheet = app.account == nil ? .signIn : .coParenting
    }

    @ViewBuilder
    private func sheetContent(_ sheet: LivingSheet) -> some View {
        switch sheet {
        case .settings: SettingsView()
        case .coParenting: CoParentingHubView()
        case .guide: AddToHomeGuideView()
        case .paywall(let trigger): PaywallView(trigger: trigger)
        case .signIn:
            SignInSheet {
                signedInForCoParenting = app.account?.signedInAt
            }
        }
    }
}
