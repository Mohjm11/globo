//  PracticeView.swift
//  Unlimited in-app practice using the same SM-2 engine as the widget.
//  Pro: native on-device pronunciation (AVSpeechSynthesizer) on every answer + speaker button.
//  Target membership: App only.

import SwiftUI

struct PracticeRound {
    let question: Question?
    private(set) var picked: Int?

    mutating func accept(_ index: Int, for displayed: Question) -> Bool {
        // A delayed tap can arrive after Next word, even when the same card reappears.
        guard picked == nil, question == displayed, displayed.choices.indices.contains(index) else { return false }
        picked = index
        return true
    }
}

struct PracticeView: View {
    let language: AppLanguage
    @Environment(StoreManager.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("speakEnabled") private var speakEnabled = true

    @State private var state = SharedStore.load()
    @State private var round = PracticeRound(question: nil)
    @State private var mood: BlobMood = .idle
    @State private var earned = 0
    @State private var counter = 0
    @State private var showPaywall = false
    private let time = TimeOfDay()

    var body: some View {
        ZStack {
            RoomBackdrop.pastel(time: time, theme: Catalog.effectiveRoom(state, isPro: store.isPro))
                .ignoresSafeArea()
            VStack(spacing: 14) {
                header
                BlobView(mood: mood,
                         outfit: Catalog.effectiveOutfit(state, isPro: store.isPro),
                         skin: Color(hex: state.skinHex), lighting: time, prop: state.prop)
                    .frame(height: 150)
                if let question = round.question { card(question) }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
        }
        .foregroundStyle(Theme.Palette.espresso)
        .onAppear { if round.question == nil { next() } }
        .sheet(isPresented: $showPaywall) { PaywallView(trigger: .general) }
    }

    private var header: some View {
        HStack {
            Label("\(state.coins)", systemImage: "star.circle.fill")
                .foregroundStyle(Theme.Palette.honey)
                .font(Theme.Typography.button)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
            Spacer()
            Button("Done") { dismiss() }.buttonStyle(PillButtonStyle(fill: Theme.Palette.cream))
        }
    }

    private func card(_ q: Question) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Text(q.prompt)
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.5)
                speakerButton(q)
            }
            if let reading = q.reading {
                Text(reading).font(Theme.Typography.caption).opacity(0.7)
            }
            ForEach(Array(q.choices.enumerated()), id: \.offset) { index, choice in
                Button { answer(index, q) } label: {
                    Text(choice)
                        .font(Theme.Typography.button)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(fill(for: index, q), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.5), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(round.picked != nil)
            }
            if let picked = round.picked {
                let correct = picked == q.correctIndex
                Text(correct ? (earned > 0 ? "Yes! +\(earned) coin\(earned == 1 ? "" : "s")" : "Yes!")
                             : "Not quite. It means “\(q.choices[q.correctIndex])”.")
                    .font(Theme.Typography.bubble)
                Button("Next word") { next() }
                    .buttonStyle(PillButtonStyle(fill: Theme.Palette.butter))
            }
        }
        .cardStyle()
    }

    private func fill(for index: Int, _ q: Question) -> Color {
        guard let picked = round.picked else { return Theme.Palette.cream }
        if index == q.correctIndex { return Theme.Palette.sage }
        return index == picked ? Theme.Palette.rose : Theme.Palette.cream.opacity(0.6)
    }

    private func speakerButton(_ q: Question) -> some View {
        Button {
            if store.isPro {
                Speaker.shared.speak(q.prompt, language: language)
            } else {
                showPaywall = true
            }
        } label: {
            Image(systemName: store.isPro ? "speaker.wave.2.fill" : "lock.fill")
                .padding(8)
                .background(Theme.Palette.butter, in: Circle())
        }
        .accessibilityLabel(store.isPro ? "Hear pronunciation" : "Pronunciation is a Blobo Pro feature")
    }

    private func answer(_ index: Int, _ q: Question) {
        guard round.accept(index, for: q) else { return }
        let correct = index == q.correctIndex
        earned = AnswerEngine.submitPractice(cardID: q.cardID, isCorrect: correct, isPro: store.isPro)
        state = SharedStore.load()
        mood = correct ? .happy : .sad
        if correct { Haptics.success(); SoundEngine.shared.play(.correct) }
        else { Haptics.wrong(); SoundEngine.shared.play(.wrong) }
        if store.isPro && speakEnabled {
            Speaker.shared.speak(q.prompt, language: language)
        }
    }

    private func next() {
        mood = .idle
        earned = 0
        counter += 1
        let now = Date()
        let slot = Slot(id: "practice-\(Int(now.timeIntervalSince1970))-\(counter)",
                        start: now, end: now.addingTimeInterval(60))
        let question = QuestionEngine.question(slot: slot, language: language, state: state)
        round = PracticeRound(question: question)
    }
}
