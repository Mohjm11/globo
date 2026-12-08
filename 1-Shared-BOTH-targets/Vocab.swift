//  Vocab.swift
//  Bundled vocabulary (zero API calls) + deterministic helpers.
//  Target membership: App + Widget. Also add Resources/vocab_*.json to BOTH targets.

import Foundation

struct VocabEntry: Codable, Identifiable, Hashable {
    let id: String
    let language: String          // "fr", "ja"
    let text: String              // shown on the widget
    let reading: String?          // romaji / pronunciation hint
    let meaning: String
    let category: String
    let contexts: [String]        // "morning" | "midday" | "evening" | "night" | "any"
}

extension AppLanguage {
    var vocabFile: String? {
        switch self {
        case .french: "vocab_french"
        case .japanese: "vocab_japanese"
        case .german: "vocab_german"
        case .spanishMX: "vocab_spanish_mx"
        }
    }
}

final class VocabBundleToken {}

final class VocabLibrary {
    static let shared = VocabLibrary()
    private var cache: [AppLanguage: [VocabEntry]] = [:]
    private var index: [String: VocabEntry] = [:]
    private let lock = NSLock()

    func entries(for language: AppLanguage) -> [VocabEntry] {
        lock.lock(); defer { lock.unlock() }
        return loadEntries(for: language)
    }

    private func loadEntries(for language: AppLanguage) -> [VocabEntry] {
        if let hit = cache[language] { return hit }
        guard let file = language.vocabFile,
              let url = Bundle(for: VocabBundleToken.self).url(forResource: file, withExtension: "json")
                        ?? Bundle.main.url(forResource: file, withExtension: "json"),
              let fileHandle = try? FileHandle(forReadingFrom: url)
        else { return [] }
        defer { try? fileHandle.close() }
        let limit = 256 * 1024
        guard let data = try? fileHandle.read(upToCount: limit + 1), data.count <= limit,
              let list = try? JSONDecoder().decode([VocabEntry].self, from: data)
        else { return [] }
        cache[language] = list
        list.forEach { index[$0.id] = $0 }
        return list
    }

    /// Finds a word in any language (used for the "latest word" which may come from any blob).
    func entryAnywhere(id: String) -> VocabEntry? {
        lock.lock(); defer { lock.unlock() }
        if let hit = index[id] { return hit }
        for language in AppLanguage.allCases { _ = loadEntries(for: language) }
        return index[id]
    }

    func entry(id: String, language: AppLanguage?) -> VocabEntry? {
        lock.lock(); defer { lock.unlock() }
        if let hit = index[id] { return hit }
        if let language { _ = loadEntries(for: language) }
        return index[id]
    }
}

// MARK: - Time-of-day context for contextual vocabulary

enum TimeContext: String {
    case morning, midday, evening, night

    init(date: Date, calendar: Calendar = .current) {
        switch calendar.component(.hour, from: date) {
        case 5..<11:  self = .morning   // coffee / breakfast
        case 11..<16: self = .midday
        case 16..<21: self = .evening   // dinner / home
        default:      self = .night     // sleep / tired
        }
    }
}

// MARK: - Stable hashing + seeded RNG (Swift's hashValue is randomized per launch)

enum StableHash {
    static func fnv1a(_ string: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in string.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }
}

struct SeededRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
