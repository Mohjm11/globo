//  RoomBackdrop.swift
//  Procedural cozy room: wall, window with time-of-day sky, floor, rug, plant, lamp glow,
//  plus Pro room themes. 100% SwiftUI shapes, no image assets.
//  Target membership: App + Widget.

import SwiftUI

enum RoomTheme: String, Codable, CaseIterable, Identifiable {
    case cozy, parisianRooftop, tokyoRainyWindow, kyotoGarden, cottagecore
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .cozy: "Cozy Room"
        case .parisianRooftop: "Parisian Rooftop Café"
        case .tokyoRainyWindow: "Tokyo Rainy Lo-Fi Window"
        case .kyotoGarden: "Kyoto Zen Garden"
        case .cottagecore: "Cozy Cottagecore"
        }
    }
    var isProOnly: Bool { self != .cozy }
}

struct RoomBackdrop: View {
    // Keep the gingham grid bounded during transient zero-width or very narrow layouts.
    static func ginghamStep(size: CGSize, floorTop: CGFloat) -> CGFloat? {
        guard size.width.isFinite, size.width > 0, size.height.isFinite, size.height > 0,
              floorTop.isFinite, floorTop > 0 else { return nil }
        return max(1, size.width / 14, floorTop / 256)
    }

    var time: TimeOfDay = TimeOfDay()
    var wallTop: Color = Theme.Palette.oat
    var wallBottom: Color = Theme.Palette.cream
    var floorColor: Color = Color(hex: 0xEADFCB)
    var dark = false
    var theme: RoomTheme = .cozy
    /// Horizontal center of the rug (unit coordinates), so it sits under the blob.
    var rugCenterX: CGFloat = 0.5

    /// Pastel wall/floor derived from the time of day (used by the app screens).
    static func pastel(time: TimeOfDay, theme: RoomTheme = .cozy, rugCenterX: CGFloat = 0.5) -> RoomBackdrop {
        let c: (Color, Color, Color, Bool)
        switch time {
        case .morning:   c = (Color(hex: 0xFBEFD2), Color(hex: 0xFAF3E6), Color(hex: 0xEBDCC0), false)
        case .afternoon: c = (Color(hex: 0xF8EDE0), Color(hex: 0xF3E4D2), Color(hex: 0xE6D5BC), false)
        case .sunset:    c = (Color(hex: 0xF8D9CC), Color(hex: 0xF2C9BA), Color(hex: 0xE2BFAE), false)
        case .night:     c = (Color(hex: 0x4A4880), Color(hex: 0x2E2C5A), Color(hex: 0x23214A), true)
        }
        return RoomBackdrop(time: time, wallTop: c.0, wallBottom: c.1, floorColor: c.2,
                            dark: c.3, theme: theme, rugCenterX: rugCenterX)
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let floorTop = h * 0.80
            let winW = min(w, h) * 0.24, winH = winW * 1.2

            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [wallTop, wallBottom], startPoint: .top, endPoint: .bottom)

                RadialGradient(colors: [time.lightColor.opacity(dark ? 0.16 : time.lightStrength * 0.6), .clear],
                               center: time.lightAnchor, startRadius: 0, endRadius: max(w, h) * 0.8)

                // Window
                ZStack {
                    RoundedRectangle(cornerRadius: winW * 0.12, style: .continuous)
                        .fill(LinearGradient(colors: [time.skyTop, time.skyBottom],
                                             startPoint: .top, endPoint: .bottom))
                    Circle().fill(celestialColor)
                        .frame(width: winW * 0.30)
                        .offset(x: winW * 0.18, y: -winH * 0.18)
                    Rectangle().fill(frame).frame(width: 2).opacity(0.7)
                    Rectangle().fill(frame).frame(height: 2).opacity(0.7)
                    RoundedRectangle(cornerRadius: winW * 0.12, style: .continuous)
                        .strokeBorder(frame, lineWidth: 3)
                }
                .frame(width: winW, height: winH)
                .offset(x: w * 0.05, y: h * 0.07)
                .opacity(0.9)

                // Floor
                Rectangle().fill(floorColor)
                    .frame(height: h - floorTop)
                    .offset(y: floorTop)
                Rectangle().fill(Theme.Palette.espresso.opacity(dark ? 0.35 : 0.08))
                    .frame(height: 2).offset(y: floorTop)

                // Rug
                Ellipse().fill(Theme.Palette.rose.opacity(dark ? 0.35 : 0.55))
                    .frame(width: w * 0.36, height: h * 0.10)
                    .overlay(Ellipse().strokeBorder(.white.opacity(0.4), lineWidth: 2).padding(4))
                    .position(x: w * rugCenterX, y: h * 0.93)

                // Plant
                plant.frame(width: w * 0.08, height: h * 0.2)
                    .position(x: w * 0.95, y: floorTop - h * 0.02)

                decor(w, h, floorTop)
            }
            .frame(width: w, height: h)
        }
    }

    private var frame: Color { dark ? Color(hex: 0x6B5F57) : Color(hex: 0xD9C7A8) }

    private var celestialColor: Color {
        switch time {
        case .morning, .afternoon: Theme.Palette.honey
        case .sunset: Color(hex: 0xFF9E7D)
        case .night: Theme.Palette.cream
        }
    }

    private var plant: some View {
        GeometryReader { g in
            ZStack {
                ForEach(0..<3, id: \.self) { i in
                    Ellipse().fill(Theme.Palette.sage)
                        .frame(width: g.size.width * 0.5, height: g.size.height * 0.5)
                        .rotationEffect(.degrees(Double(i - 1) * 35))
                        .offset(y: -g.size.height * 0.15)
                }
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Theme.Palette.crust)
                    .frame(width: g.size.width * 0.7, height: g.size.height * 0.34)
                    .offset(y: g.size.height * 0.33)
            }
            .frame(width: g.size.width, height: g.size.height)
        }
    }

    // MARK: Pro room themes (all procedural)

    @ViewBuilder
    private func decor(_ w: CGFloat, _ h: CGFloat, _ floorTop: CGFloat) -> some View {
        switch theme {
        case .cozy:
            EmptyView()

        case .parisianRooftop:
            ZStack(alignment: .topLeading) {
                Path { p in
                    p.move(to: CGPoint(x: 0, y: floorTop))
                    let steps: [(CGFloat, CGFloat)] = [(0, 0.74), (0.18, 0.68), (0.30, 0.74), (0.42, 0.70),
                                                       (0.52, 0.76), (0.66, 0.69), (0.80, 0.73), (1, 0.70)]
                    for (x, y) in steps { p.addLine(to: CGPoint(x: x * w, y: y * h)) }
                    p.addLine(to: CGPoint(x: w, y: floorTop))
                    p.closeSubpath()
                }
                .fill(Color(hex: 0x8C6F6A).opacity(dark ? 0.5 : 0.35))
                ForEach([0.18, 0.66] as [CGFloat], id: \.self) { x in
                    Rectangle().fill(Color(hex: 0x8C6F6A).opacity(dark ? 0.5 : 0.4))
                        .frame(width: w * 0.04, height: h * 0.07)
                        .position(x: w * x, y: h * 0.66)
                }
                ForEach(0..<9, id: \.self) { i in
                    Circle().fill(Theme.Palette.honey)
                        .frame(width: 6, height: 6)
                        .shadow(color: Theme.Palette.honey, radius: 4)
                        .position(x: w * (0.08 + CGFloat(i) * 0.105),
                                  y: h * (0.05 + 0.025 * CGFloat(sin(Double(i) * 1.2))))
                }
            }
            .frame(width: w, height: h)

        case .tokyoRainyWindow:
            ZStack {
                ForEach(0..<18, id: \.self) { i in
                    Capsule().fill(.white.opacity(0.28))
                        .frame(width: 1.5, height: h * 0.09)
                        .rotationEffect(.degrees(12))
                        .position(x: w * CGFloat((i * 37) % 100) / 100,
                                  y: h * CGFloat((i * 53) % 100) / 100)
                }
                Capsule().strokeBorder(Color(hex: 0xFF7AB8), lineWidth: 3)
                    .frame(width: w * 0.22, height: h * 0.08)
                    .shadow(color: Color(hex: 0xFF7AB8), radius: 6)
                    .position(x: w * 0.80, y: h * 0.14)
                Capsule().strokeBorder(Color(hex: 0x7AD7FF), lineWidth: 3)
                    .frame(width: w * 0.14, height: h * 0.06)
                    .shadow(color: Color(hex: 0x7AD7FF), radius: 6)
                    .position(x: w * 0.62, y: h * 0.24)
            }
            .frame(width: w, height: h)

        case .kyotoGarden:
            ZStack {
                ForEach(0..<3, id: \.self) { i in
                    Capsule().fill(Color(hex: 0x8FB08A).opacity(0.8))
                        .frame(width: w * 0.022, height: h * 0.62)
                        .position(x: w * (0.80 + 0.045 * CGFloat(i)), y: floorTop - h * 0.28 + CGFloat(i) * 6)
                }
                Ellipse().fill(Color(hex: 0xB9B4AB))
                    .frame(width: w * 0.08, height: h * 0.04)
                    .position(x: w * 0.70, y: floorTop + h * 0.06)
                ForEach(1..<3, id: \.self) { r in
                    Ellipse().strokeBorder(.white.opacity(0.4), lineWidth: 1.5)
                        .frame(width: w * (0.08 + 0.05 * CGFloat(r)), height: h * (0.04 + 0.025 * CGFloat(r)))
                        .position(x: w * 0.70, y: floorTop + h * 0.06)
                }
            }
            .frame(width: w, height: h)

        case .cottagecore:
            ZStack {
                Canvas { ctx, size in
                    guard let step = Self.ginghamStep(size: size, floorTop: floorTop) else { return }
                    for x in stride(from: CGFloat.zero, to: size.width, by: step) {
                        ctx.fill(Path(CGRect(x: x, y: 0, width: step / 2, height: size.height)),
                                 with: .color(Theme.Palette.rose.opacity(0.10)))
                    }
                    for y in stride(from: CGFloat.zero, to: floorTop, by: step) {
                        ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: step / 2)),
                                 with: .color(Theme.Palette.rose.opacity(0.10)))
                    }
                }
                ForEach(0..<7, id: \.self) { i in
                    ZStack {
                        Circle().fill(Theme.Palette.rose).frame(width: 12, height: 12)
                        Circle().fill(Theme.Palette.honey).frame(width: 5, height: 5)
                    }
                    .position(x: w * (0.10 + CGFloat(i) * 0.13), y: floorTop - 4)
                }
            }
            .frame(width: w, height: h)
        }
    }
}
