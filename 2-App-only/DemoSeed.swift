//  DemoSeed.swift
//  Launch with `-demo` to skip onboarding and fill the app with sample data.
//  Used by the free cloud build to take screenshots of every tab. Harmless in normal use.
//  Target membership: App only.

import Foundation

enum DemoSeed {
    static var isOn: Bool { CommandLine.arguments.contains("-demo") }

    @MainActor
    static func makeAppState() -> AppState {
        let defaults = UserDefaults(suiteName: "globo.demo") ?? .standard
        defaults.removePersistentDomain(forName: "globo.demo")
        SharedStore.erase()

        let app = AppState(defaults: defaults)
        app.declareAge(birthMonth: 1, birthYear: 1990, region: "US", storefrontAlpha3: "USA")
        app.recordConsent(region: "US")
        app.completeOnboarding(profile: BlobProfile(language: .french, outfit: .frenchBeret,
                                                    skinHex: 0xF7E5A3, name: "Mochi"))
        let now = Date()
        SharedStore.mutate { s in
            s.coins = 240; s.lifetimeCoins = 240
            s.streak = 5; s.totalAnswered = 30; s.totalCorrect = 24
            s.lastAnsweredAt = now.addingTimeInterval(-3600)
            s.lastActiveDay = Calendar.current.startOfDay(for: now)
            s.lastWordID = "fr_cafe"
            for id in ["fr_cafe", "fr_petitdej", "fr_pain", "fr_lait", "fr_bonjour", "fr_merci",
                       "fr_eau", "fr_dejeuner", "fr_dormir", "fr_nuit", "fr_lune", "fr_bonnenuit"] {
                var card = CardState.new(id: id, now: now)
                SM2.review(&card, correct: true, now: now)
                s.cards[id] = card
            }
        }
        return app
    }
}
