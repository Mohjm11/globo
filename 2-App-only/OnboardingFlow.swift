//  OnboardingFlow.swift
//  Age gate -> mandatory ToS/Privacy checkbox -> language & blob setup.
//  Target membership: App only.

import SwiftUI
import StoreKit

// MARK: - Root

struct RootView: View {
    @Environment(AppState.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var health = SharedStore.Health.ready
    @State private var confirmRecovery = false

    var body: some View {
        Group {
            if app.onboardingComplete && app.hasCurrentConsent {
                if health == .ready {
                    MainTabs()
                } else {
                    ContentUnavailableView {
                        Label("Saved progress unavailable", systemImage: "exclamationmark.circle")
                    } description: {
                        Text(health == .corrupt ? "Blobo couldn't read the saved progress on this device."
                             : "Unlock your device and try opening your saved progress again.")
                    } actions: {
                        Button("Try again", action: checkProgress)
                        if health == .corrupt {
                            Button("Reset local progress", role: .destructive) { confirmRecovery = true }
                        }
                    }
                }
            } else {
                OnboardingFlow()
            }
        }
        .onAppear(perform: checkProgress)
        .onChange(of: app.onboardingComplete) { checkProgress() }
        .onChange(of: scenePhase) { if scenePhase == .active { checkProgress() } }
        .confirmationDialog("Reset local progress?", isPresented: $confirmRecovery, titleVisibility: .visible) {
            Button("Reset local progress", role: .destructive) {
                if let profile = app.profile { SharedStore.syncProfile(profile, recoverCorruption: true) }
                checkProgress()
            }
        } message: {
            Text("This resets answers, coins and items saved on this device.")
        }
    }

    private func checkProgress() {
        guard app.onboardingComplete, let profile = app.profile else { return }
        SharedStore.migrateLegacyIfNeeded()
        let snapshot = SharedStore.snapshot()
        health = snapshot.health
        if health == .ready && snapshot.state.language == nil && !SharedStore.syncProfile(profile) {
            health = .unavailable
        }
    }
}

// MARK: - Flow

struct OnboardingFlow: View {
    @Environment(AppState.self) private var app

    private enum Step { case age, consent, setup }
    @State private var step: Step?
    @State private var language: AppLanguage?
    @State private var outfit: BlobOutfit = .none
    @State private var skinHex: UInt32 = 0xF7E5A3
    @State private var name = ""
    @State private var setupMessage: String?

    private let time = TimeOfDay()

    var body: some View {
        ZStack {
            LightingBackdrop(time: time)
            VStack(spacing: 14) {
                BlobView(mood: language == nil ? .idle : .happy,
                         outfit: step == .setup ? outfit : .none,
                         skin: Color(hex: skinHex), lighting: time)
                    .frame(height: step == .setup ? 130 : 170)
                SpeechBubble(text: bubbleText)

                ScrollView {
                    Group {
                        switch step {
                        case .age:
                            AgeGateView { month, year in
                                Task { @MainActor in
                                    // Strictest of device region and App Store country decides the minimum age.
                                    let storefront = await Storefront.current?.countryCode
                                    app.declareAge(birthMonth: month, birthYear: year,
                                                   storefrontAlpha3: storefront)
                                    go(.consent)
                                }
                            }
                        case .consent:
                            ConsentView(tier: app.tier ?? .restricted) {
                                app.recordConsent()
                                if !app.onboardingComplete { go(.setup) }
                            }
                        case .setup:
                            SetupView(language: $language, outfit: $outfit,
                                      skinHex: $skinHex, name: $name, onFinish: finish)
                        case nil:
                            EmptyView()
                        }
                    }
                    .transition(.asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .leading).combined(with: .opacity)))
                    .padding(.horizontal, 20)
                    .padding(.bottom, 24)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .padding(.top, 12)
        }
        .foregroundStyle(Theme.Palette.espresso)
        .onAppear(perform: resume)
        .alert("Couldn't save your blob", isPresented: Binding(get: { setupMessage != nil },
                                                               set: { if !$0 { setupMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(setupMessage ?? "") }
    }

    private var bubbleText: String {
        switch step {
        case .age, nil: "Welcome to Blobo! I'm your blob. Let's get to know each other."
        case .consent: "Quick grown-up stuff first!"
        case .setup:
            if let language {
                name.isEmpty ? "\(language.greeting) Pick my look!" : "\(name)… I love it!"
            } else { "What should we learn together?" }
        }
    }

    private func resume() {
        guard step == nil else { return }
        if app.tier == nil { step = .age }
        else if !app.hasCurrentConsent { step = .consent }
        else { step = .setup }
    }

    private func go(_ next: Step) {
        withAnimation(Theme.Motion.soft) { step = next }
    }

    private func finish() {
        guard let language else { return }
        let profile = BlobProfile(language: language, outfit: outfit, skinHex: skinHex,
                                  name: BlobNameValidator.clean(name))
        if !app.completeOnboarding(profile: profile, recoverCorruption: true) {
            setupMessage = "Your device storage wasn't available. Please try again."
        }
    }
}

// MARK: - Step 1: Age gate (neutral: no cutoff hinted, no birth date stored)

struct AgeGateView: View {
    var onSubmit: (_ month: Int, _ year: Int) -> Void
    @State private var month: Int?
    @State private var year: Int?

    private let birthCalendar = AgePolicy.birthCalendar()

    private var years: [Int] {
        let y = birthCalendar.component(.year, from: .now)
        return Array((y - 100...y).reversed())
    }

    var body: some View {
        VStack(spacing: 16) {
            Text("When's your birthday?").font(Theme.Typography.title)
            if Calendar.current.identifier != .gregorian {
                Text("Use the Gregorian calendar.").font(Theme.Typography.caption)
            }
            Text("This helps us set up the right experience. We don't save your birth date.")
                .font(Theme.Typography.caption)
                .multilineTextAlignment(.center)

            HStack(spacing: 12) {
                Picker("Month", selection: $month) {
                    Text("Month").tag(Int?.none)
                    ForEach(1...12, id: \.self) { m in
                        Text(birthCalendar.monthSymbols[m - 1]).tag(Int?.some(m))
                    }
                }
                .menuPill()
                Picker("Year", selection: $year) {
                    Text("Year").tag(Int?.none)
                    ForEach(years, id: \.self) { y in
                        Text(String(y)).tag(Int?.some(y))
                    }
                }
                .menuPill()
            }

            Button("Continue") {
                if let month, let year { onSubmit(month, year) }
            }
            .buttonStyle(PillButtonStyle())
            .disabled(month == nil || year == nil)
            .opacity(month == nil || year == nil ? 0.45 : 1)
        }
        .cardStyle()
    }
}

// MARK: - Step 2: Hard-gated ToS / Privacy consent (unchecked by default)

struct ConsentView: View {
    let tier: AccessTier
    var onAccept: () -> Void
    @State private var agreed = false
    @State private var sheet: PolicyKind?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Before we start").font(Theme.Typography.title)

            if tier == .restricted {
                Label("Your blob lives only on this device. Sharing and Co-Parenting are turned off. "
                      + "Please read this with a parent or guardian.",
                      systemImage: "lock.heart.fill")
                    .font(Theme.Typography.caption)
                    .padding(12)
                    .background(Theme.Palette.sage.opacity(0.45),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 6) {
                Label("No ads. No trackers.", systemImage: "hand.raised.fill")
                Label("Your progress stays on your phone.", systemImage: "iphone")
                Label("Delete everything anytime in Settings.", systemImage: "trash")
            }
            .font(Theme.Typography.caption)

            HStack(alignment: .top, spacing: 12) {
                Button {
                    agreed.toggle()
                    Haptics.squish()
                } label: {
                    Image(systemName: agreed ? "checkmark.square.fill" : "square")
                        .font(.title2)
                        .symbolRenderingMode(.hierarchical)
                        .contentTransition(.symbolEffect(.replace))
                }
                .accessibilityLabel("I agree to the Terms of Service and Privacy Policy")
                .accessibilityValue(agreed ? "checked" : "unchecked")

                Text("I agree to the [Terms of Service](blob://terms) and [Privacy Policy](blob://privacy).")
                    .font(Theme.Typography.vocab)
                    .tint(Theme.Palette.beretRed)
                    .environment(\.openURL, OpenURLAction { url in
                        guard url.scheme == "blob", let host = url.host,
                              let kind = PolicyKind(rawValue: host) else { return .systemAction }
                        sheet = kind
                        return .handled
                    })
            }

            Button("Continue", action: onAccept)
                .buttonStyle(PillButtonStyle())
                .frame(maxWidth: .infinity)
                .disabled(!agreed)
                .opacity(agreed ? 1 : 0.45)
        }
        .cardStyle()
        .sheet(item: $sheet) { PolicyView(kind: $0) }
    }
}

enum PolicyKind: String, Identifiable {
    case terms, privacy
    var id: String { rawValue }
    var title: String { self == .terms ? "Terms of Use" : "Privacy Policy" }
    var version: String { self == .terms ? LegalVersion.terms : LegalVersion.privacy }
    var resourceName: String { rawValue }   // terms.txt / privacy.txt in the app bundle

    /// Loads the bundled policy (Resources/terms.txt, privacy.txt). Hosted copies should match.
    var body: String {
        if let url = Bundle.main.url(forResource: resourceName, withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        return "\(title) (version \(version))\n\nText unavailable. Please see our website."
    }
}

struct PolicyView: View {
    let kind: PolicyKind
    @Environment(\.dismiss) private var dismiss
    @State private var relatedPolicy: PolicyKind?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if kind == .terms {
                        Button("Privacy Policy") { relatedPolicy = .privacy }
                        Link("Apple subscription settings", destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
                    }
                    Text(kind.body).textSelection(.enabled)
                }
                .font(Theme.Typography.vocab)
                .padding()
            }
            .sheet(item: $relatedPolicy) { PolicyView(kind: $0) }
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

// MARK: - Step 3: Language & blob selection

struct SetupView: View {
    @Binding var language: AppLanguage?
    @Binding var outfit: BlobOutfit
    @Binding var skinHex: UInt32
    @Binding var name: String
    var onFinish: () -> Void

    private let skins: [UInt32] = [0xF7E5A3, 0xB8CDB2, 0xA8CDE8, 0xF4C6C0, 0xE1D4F0]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Choose your language").font(Theme.Typography.title)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(AppLanguage.allCases.filter { $0.isAvailable }) { lang in
                    languageCard(lang)
                }
            }
            Text("Free plan includes 1 language. Pro unlocks more.")
                .font(Theme.Typography.fine).opacity(0.7)

            if let language {
                Group {
                    Text("Pick an outfit").font(Theme.Typography.bubble)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(language.outfits) { o in chip(o.displayName, selected: outfit == o) { outfit = o } }
                        }
                    }

                    Text("Blob color").font(Theme.Typography.bubble)
                    HStack(spacing: 12) {
                        ForEach(skins, id: \.self) { hex in
                            Circle().fill(Color(hex: hex))
                                .frame(width: 36, height: 36)
                                .overlay(Circle().strokeBorder(Theme.Palette.espresso,
                                                               lineWidth: skinHex == hex ? 3 : 0))
                                .onTapGesture { skinHex = hex; Haptics.squish() }
                                .accessibilityLabel("Blob color")
                                .accessibilityAddTraits(skinHex == hex ? .isSelected : [])
                        }
                    }

                    Text("Name your blob").font(Theme.Typography.bubble)
                    TextField("Mochi", text: $name)
                        .font(Theme.Typography.vocab)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .padding(12)
                        .background(Theme.Palette.cream, in: Capsule())
                        .onChange(of: name) { _, new in
                            if new.count > 16 { name = String(new.prefix(16)) }
                        }
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))

                Button("Adopt my blob", action: onFinish)
                    .buttonStyle(PillButtonStyle(fill: Theme.Palette.butter))
                    .frame(maxWidth: .infinity)
            }
        }
        .animation(Theme.Motion.soft, value: language)
        .cardStyle()
    }

    private func languageCard(_ lang: AppLanguage) -> some View {
        let selected = language == lang
        return Button {
            language = lang
            outfit = lang.outfits.first ?? .none
            Haptics.squish()
        } label: {
            VStack(spacing: 4) {
                Text(lang.greeting).font(Theme.Typography.bubble)
                Text(lang.displayName).font(Theme.Typography.caption)
            }
            .frame(maxWidth: .infinity, minHeight: 74)
            .background(selected ? Theme.Palette.sage : Theme.Palette.cream,
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Theme.Palette.espresso.opacity(selected ? 0.8 : 0.1), lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func chip(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: { action(); Haptics.squish() }) {
            Text(text).font(Theme.Typography.button)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(selected ? Theme.Palette.butter : Theme.Palette.cream, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.Palette.espresso.opacity(selected ? 0.8 : 0.1)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Shared UI

struct SpeechBubble: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Theme.Typography.bubble)
            .foregroundStyle(Theme.Palette.espresso)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(Theme.Palette.cream,
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(alignment: .top) {
                BubbleTail().fill(Theme.Palette.cream)
                    .frame(width: 18, height: 10).offset(y: -9)
            }
            .shadow(color: Theme.Palette.espresso.opacity(0.1), radius: 6, y: 3)
            .padding(.horizontal, 24)
            .animation(Theme.Motion.soft, value: text)
    }
}

private struct BubbleTail: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.midX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

extension View {
    /// Frosted glass over warm cream so ink stays readable on any lighting state.
    func cardStyle() -> some View {
        padding(20)
            .frame(maxWidth: .infinity)
            .background(
                ZStack {
                    Theme.Palette.cream.opacity(0.7)
                    Rectangle().fill(.ultraThinMaterial)
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            )
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(.white.opacity(0.6), lineWidth: 1))
            .shadow(color: Theme.Palette.espresso.opacity(0.1), radius: 12, y: 6)
    }

    func menuPill() -> some View {
        pickerStyle(.menu)
            .tint(Theme.Palette.espresso)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(Theme.Palette.cream, in: Capsule())
    }
}

#Preview {
    RootView().environment(AppState(defaults: UserDefaults(suiteName: "preview")))
}
