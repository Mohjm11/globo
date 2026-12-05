//  Models.swift
//  Small shared models so the widget target does not need AppState.swift.
//  Target membership: App + Widget.

import SwiftUI

enum AppLanguage: String, Codable, CaseIterable, Identifiable {
    case french, japanese, german, spanishMX
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .french: "French"
        case .japanese: "Japanese"
        case .german: "German"
        case .spanishMX: "Spanish (Mexico)"
        }
    }
    /// Shown on the card instead of a flag (languages are not countries).
    var greeting: String {
        switch self {
        case .french: "Bonjour!"
        case .japanese: "こんにちは!"
        case .german: "Hallo!"
        case .spanishMX: "¡Hola!"
        }
    }
    var isAvailable: Bool { true }

    init?(vocabCode: String) {
        switch vocabCode {
        case "fr": self = .french
        case "ja": self = .japanese
        case "de": self = .german
        case "es": self = .spanishMX
        default: return nil
        }
    }

    /// BCP-47 code for on-device text-to-speech.
    var speechCode: String {
        switch self {
        case .french: "fr-FR"
        case .japanese: "ja-JP"
        case .german: "de-DE"
        case .spanishMX: "es-MX"
        }
    }

    /// Free starter outfits chosen at onboarding. More live in the shop (Catalog.swift).
    var outfits: [BlobOutfit] {
        switch self {
        case .french: [.frenchBeret, .none]
        case .japanese: [.hachimaki, .none]
        case .german: [.lederhosen, .none]
        case .spanishMX: [.sombrero, .none]
        }
    }
}

struct BlobProfile: Codable {
    var language: AppLanguage
    var outfit: BlobOutfit
    var skinHex: UInt32
    var name: String
    var skin: Color { Color(hex: skinHex) }
}

/// Blob names can appear to a Co-Parenting partner, so keep them simple and safe:
/// letters, numbers, spaces and hyphens only (no links, no symbols), max 16 characters.
enum BlobNameValidator {
    static func clean(_ raw: String, fallback: String = "Mochi") -> String {
        let allowed = raw.filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" }
        let collapsed = allowed.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        let trimmed = String(collapsed.prefix(16)).trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? fallback : trimmed
    }
}
