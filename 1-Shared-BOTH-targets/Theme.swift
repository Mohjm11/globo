//  Theme.swift
//  Cozy Kawaii Editorial design system. $0: system fonts, no assets.
//  Target membership: App + Widget extension.

import SwiftUI
import CoreHaptics
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Color helper

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

// MARK: - Tokens

enum Theme {

    enum Palette {
        static let oat       = Color(hex: 0xFAF7F2)   // background
        static let cream     = Color(hex: 0xFFFDF8)
        static let espresso  = Color(hex: 0x2A2421)   // ink (never pure black)
        static let sage      = Color(hex: 0xB8CDB2)
        static let butter    = Color(hex: 0xF7E5A3)
        static let rose      = Color(hex: 0xDDA7A1)
        static let sky       = Color(hex: 0xA8CDE8)
        static let blush     = Color(hex: 0xF2A7A0)
        static let honey     = Color(hex: 0xF2C14E)
        static let beretRed  = Color(hex: 0xC4543F)
        static let crust     = Color(hex: 0xE2B06A)
        static let crustDark = Color(hex: 0xB98445)
    }

    /// SF Pro Rounded for headers + speech bubbles; default design for vocabulary.
    /// Text styles keep Dynamic Type working.
    enum Typography {
        static let display  = SwiftUI.Font.system(.largeTitle, design: .rounded, weight: .bold)
        static let title    = SwiftUI.Font.system(.title2, design: .rounded, weight: .bold)
        static let bubble   = SwiftUI.Font.system(.headline, design: .rounded, weight: .semibold)
        static let button   = SwiftUI.Font.system(.subheadline, design: .rounded, weight: .bold)
        static let vocab    = SwiftUI.Font.system(.body, design: .default, weight: .medium)
        static let caption  = SwiftUI.Font.system(.caption, design: .rounded, weight: .medium)
        static let fine     = SwiftUI.Font.system(.caption2, design: .default, weight: .regular)
    }

    enum Motion {
        /// Poke / squash recovery: bouncy, visibly wobbly.
        static let jelly  = Animation.spring(response: 0.42, dampingFraction: 0.30)
        /// Quick compression on touch-down.
        static let squash = Animation.spring(response: 0.16, dampingFraction: 0.85)
        /// Correct-answer pop.
        static let pop    = Animation.spring(response: 0.32, dampingFraction: 0.55)
        /// Layout / state changes.
        static let soft   = Animation.spring(response: 0.50, dampingFraction: 0.82)
        static let breathe = Animation.easeInOut(duration: 2.4).repeatForever(autoreverses: true)
    }

    enum Radius {
        static let pill: CGFloat = 999
        static let card: CGFloat = 28
    }
}

// MARK: - Time-of-day lighting

enum TimeOfDay: CaseIterable, Identifiable {
    case morning, afternoon, sunset, night

    var id: Self { self }

    init(date: Date = .now, calendar: Calendar = .current) {
        switch calendar.component(.hour, from: date) {
        case 5..<12:  self = .morning     // golden sunlight
        case 12..<17: self = .afternoon   // warm glow
        case 17..<20: self = .sunset      // peach
        default:      self = .night       // lamplight + indigo
        }
    }

    var skyTop: Color {
        switch self {
        case .morning:   Color(hex: 0xFFF1CC)
        case .afternoon: Color(hex: 0xFFF9EE)
        case .sunset:    Color(hex: 0xFFC9A8)
        case .night:     Color(hex: 0x3B3A6B)
        }
    }
    var skyBottom: Color {
        switch self {
        case .morning:   Color(hex: 0xFAF7F2)
        case .afternoon: Color(hex: 0xF6EBD8)
        case .sunset:    Color(hex: 0xF7E3D8)
        case .night:     Color(hex: 0x1F1D3A)
        }
    }
    /// Key light that rakes across the blob.
    var lightColor: Color {
        switch self {
        case .morning:   Color(hex: 0xFFD98A)
        case .afternoon: Color(hex: 0xFFF3D0)
        case .sunset:    Color(hex: 0xFFA98A)
        case .night:     Color(hex: 0xFFD49A)   // lamplight
        }
    }
    var lightStrength: Double {
        switch self {
        case .morning: 0.38
        case .afternoon: 0.26
        case .sunset: 0.38
        case .night: 0.24
        }
    }
    var lightAnchor: UnitPoint {
        switch self {
        case .morning:   UnitPoint(x: 0.25, y: 0.20)
        case .afternoon: UnitPoint(x: 0.50, y: 0.10)
        case .sunset:    UnitPoint(x: 0.85, y: 0.30)
        case .night:     UnitPoint(x: 0.20, y: 0.30)
        }
    }
    /// Multiplied over the whole figure for a subtle color-temperature shift.
    var ambient: Color {
        switch self {
        case .morning:   Color(hex: 0xFFF6E0)
        case .afternoon: Color(hex: 0xFFFFFF)
        case .sunset:    Color(hex: 0xFFE6D6)
        case .night:     Color(hex: 0xC8CBEE)
        }
    }
    var isDark: Bool { self == .night }
    var textColor: Color { isDark ? Theme.Palette.oat : Theme.Palette.espresso }
}

struct LightingBackdrop: View {
    var time: TimeOfDay = TimeOfDay()

    var body: some View {
        ZStack {
            LinearGradient(colors: [time.skyTop, time.skyBottom],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [time.lightColor.opacity(time.lightStrength + 0.1), .clear],
                           center: time.lightAnchor, startRadius: 0, endRadius: 320)
            if time == .night { StarField() }
        }
        .ignoresSafeArea()
    }
}

/// Deterministic stars (no randomness, so widget timelines render identically).
private struct StarField: View {
    var body: some View {
        Canvas { ctx, size in
            for i in 0..<28 {
                let x = (Double((i * 73) % 100) / 100) * size.width
                let y = (Double((i * 41) % 60) / 100) * size.height
                let r = 0.8 + Double(i % 3) * 0.5
                ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r * 2, height: r * 2)),
                         with: .color(.white.opacity(0.35 + Double(i % 4) * 0.12)))
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Haptics (CoreHaptics patterns, UIKit fallback, honors the Settings toggle)

enum Haptics {
    private static var enabled: Bool {
        UserDefaults.standard.object(forKey: "hapticsEnabled") as? Bool ?? true
    }

    private static let engine: CHHapticEngine? = {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return nil }
        let e = try? CHHapticEngine()
        e?.isAutoShutdownEnabled = true
        return e
    }()

    private static func tap(_ intensity: Float, _ sharpness: Float, at time: TimeInterval) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticTransient,
                      parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                                   CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)],
                      relativeTime: time)
    }

    private static func rumble(_ intensity: Float, at time: TimeInterval, duration: TimeInterval) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticContinuous,
                      parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                                   CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.1)],
                      relativeTime: time, duration: duration)
    }

    private static func play(_ events: [CHHapticEvent]) -> Bool {
        guard let engine else { return false }
        do {
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try engine.start()
            try player.start(atTime: CHHapticTimeImmediate)
            return true
        } catch { return false }
    }

    /// Jelly poke: a crisp tap followed by a soft wobble.
    static func squish() {
        guard enabled else { return }
        if !play([tap(0.9, 0.25, at: 0), rumble(0.35, at: 0.02, duration: 0.12)]) {
            #if canImport(UIKit) && !os(watchOS)
            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.9)
            #endif
        }
    }

    /// Happy ascending triple tap.
    static func success() {
        guard enabled else { return }
        if !play([tap(0.6, 0.5, at: 0), tap(0.8, 0.6, at: 0.09), tap(1.0, 0.8, at: 0.18)]) {
            #if canImport(UIKit) && !os(watchOS)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            #endif
        }
    }

    /// Gentle double thud.
    static func wrong() {
        guard enabled else { return }
        if !play([tap(0.7, 0.2, at: 0), tap(0.5, 0.1, at: 0.12)]) {
            #if canImport(UIKit) && !os(watchOS)
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            #endif
        }
    }
}

// MARK: - Pill button style (soft inner highlight)

struct PillButtonStyle: ButtonStyle {
    var fill: Color = Theme.Palette.sage
    var ink: Color = Theme.Palette.espresso

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Typography.button)
            .foregroundStyle(ink)
            .padding(.horizontal, 20).padding(.vertical, 12)
            .background(
                Capsule().fill(fill)
                    .overlay(Capsule().strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.7), .clear],
                                       startPoint: .top, endPoint: .center), lineWidth: 2))
                    .shadow(color: Theme.Palette.espresso.opacity(0.12), radius: 6, y: 3)
            )
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(Theme.Motion.pop, value: configuration.isPressed)
    }
}
