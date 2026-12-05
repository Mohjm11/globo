//  BlobView.swift
//  100% procedural blob: zero image assets.
//  BlobFigure = pure, stateless drawing (safe for WidgetKit).
//  BlobView   = interactive wrapper (jelly physics, blinking, haptics) for the app.
//  Target membership: App + Widget extension.

import SwiftUI

// MARK: - Models

enum BlobMood: CaseIterable, Identifiable {
    case idle, happy, sad, sleepy
    var id: Self { self }
}

enum BlobOutfit: String, CaseIterable, Identifiable, Codable {
    case none
    case frenchBeret      // felt beret + baguette
    case hachimaki        // headband with sun disc
    case tokyoHoodie      // oversized streetwear hoodie (shop)
    case lederhosen       // leather shorts, suspenders, alpine hat
    case sombrero         // woven straw sombrero
    case luchadorMask     // pastel luchador mask (shop)
    case starCrown        // holographic halo (Blobo Pro VIP)
    var id: String { rawValue }
}

enum BlobProp: String, CaseIterable, Identifiable, Codable {
    case none, coffee, book, balloon
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .none: "No prop"
        case .coffee: "Coffee"
        case .book: "Book"
        case .balloon: "Balloon"
        }
    }
}

// MARK: - Shapes

struct BlobBodyShape: Shape {
    var wobble: CGFloat = 0
    var animatableData: CGFloat {
        get { wobble }
        set { wobble = newValue }
    }

    func path(in r: CGRect) -> Path {
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height)
        }
        let s = wobble * 0.06
        var p = Path()
        p.move(to: P(0.08, 0.78))
        p.addCurve(to: P(0.50, 0.07), control1: P(0.00, 0.36 + s), control2: P(0.20 + s, 0.07))
        p.addCurve(to: P(0.92, 0.78), control1: P(0.80 + s, 0.07), control2: P(1.00, 0.36 - s))
        p.addCurve(to: P(0.08, 0.78), control1: P(0.92, 0.99), control2: P(0.08, 0.99))
        p.closeSubpath()
        return p
    }
}

private struct ArcEye: Shape {
    var up: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        if up {   // happy "^"
            p.move(to: CGPoint(x: r.minX, y: r.maxY))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY),
                           control: CGPoint(x: r.midX, y: r.minY - r.height * 0.6))
        } else {  // closed "u"
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY),
                           control: CGPoint(x: r.midX, y: r.maxY + r.height * 0.6))
        }
        return p
    }
}

private struct MouthShape: Shape {
    var mood: BlobMood
    func path(in r: CGRect) -> Path {
        var p = Path()
        switch mood {
        case .idle:
            p.move(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.3))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.3),
                           control: CGPoint(x: r.midX, y: r.maxY))
        case .happy:
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY),
                           control: CGPoint(x: r.midX, y: r.maxY * 1.9))
            p.closeSubpath()
        case .sad:
            p.move(to: CGPoint(x: r.minX, y: r.maxY))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY),
                           control: CGPoint(x: r.midX, y: r.minY - r.height * 0.3))
        case .sleepy:
            p.addEllipse(in: CGRect(x: r.midX - r.width * 0.15, y: r.minY,
                                    width: r.width * 0.3, height: r.height * 0.8))
        }
        return p
    }
}

struct SparkleShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY)
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.midY), control: c)
        p.addQuadCurve(to: CGPoint(x: r.midX, y: r.maxY), control: c)
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.midY), control: c)
        p.addQuadCurve(to: CGPoint(x: r.midX, y: r.minY), control: c)
        p.closeSubpath()
        return p
    }
}

struct HeartShape: Shape {
    func path(in r: CGRect) -> Path {
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height)
        }
        var p = Path()
        p.move(to: P(0.5, 1))
        p.addCurve(to: P(0, 0.3), control1: P(0.2, 0.85), control2: P(0, 0.55))
        p.addCurve(to: P(0.5, 0.3), control1: P(0, -0.05), control2: P(0.5, -0.05))
        p.addCurve(to: P(1, 0.3), control1: P(0.5, -0.05), control2: P(1, -0.05))
        p.addCurve(to: P(0.5, 1), control1: P(1, 0.55), control2: P(0.8, 0.85))
        p.closeSubpath()
        return p
    }
}

private struct DropShape: Shape {
    func path(in r: CGRect) -> Path {
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height)
        }
        var p = Path()
        p.move(to: P(0.5, 0))
        p.addCurve(to: P(0.5, 1), control1: P(1.1, 0.55), control2: P(0.95, 1))
        p.addCurve(to: P(0.5, 0), control1: P(0.05, 1), control2: P(-0.1, 0.55))
        return p
    }
}

private struct MaskBand: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.14))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.14))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.58))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.58),
                       control: CGPoint(x: r.midX, y: r.minY + r.height * 0.72))
        p.closeSubpath()
        return p
    }
}

private struct HoodieCut: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.70))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.70),
                       control: CGPoint(x: r.midX, y: r.minY + r.height * 0.56))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

private struct Neckline: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.70))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.70),
                       control: CGPoint(x: r.midX, y: r.minY + r.height * 0.56))
        return p
    }
}

private extension View {
    /// Position by unit coordinates inside a size.
    func at(_ x: CGFloat, _ y: CGFloat, in s: CGSize) -> some View {
        position(x: x * s.width, y: y * s.height)
    }
}

// MARK: - Stateless figure (use this in the widget)

struct BlobFigure: View {
    var mood: BlobMood = .idle
    var outfit: BlobOutfit = .none
    var skin: Color = Theme.Palette.butter
    var lighting: TimeOfDay = TimeOfDay()
    var eyesClosed = false
    /// 0...1 progress of floating hearts/sparkles (happy only).
    var floatPhase: CGFloat = 0.5
    var wobble: CGFloat = 0
    /// Degrees; used for the wrong-answer head tilt.
    var tilt: Double = 0
    var prop: BlobProp = .none

    private let ink = Theme.Palette.espresso

    var body: some View {
        GeometryReader { geo in
            let s = geo.size
            ZStack {
                groundShadow(s)
                if outfit == .frenchBeret && prop == .none { baguette(s) }
                bodyLayer(s)
                if outfit == .tokyoHoodie { hoodie(s) }
                if outfit == .lederhosen { lederhosen(s) }
                if outfit == .luchadorMask { luchadorMask(s) }
                if outfit == .hachimaki { hachimaki(s) }
                face(s)
                if outfit == .frenchBeret { beret(s) }
                if outfit == .lederhosen { alpineHat(s) }
                if outfit == .sombrero { sombrero(s) }
                if outfit == .starCrown { starCrown(s) }
                if (outfit == .frenchBeret || prop != .none) && mood != .sad { arm(s) }
                if prop != .none { propLayer(s) }
                if mood == .sleepy { blanket(s) }
                effects(s)
            }
            .frame(width: s.width, height: s.height)
            .colorMultiply(lighting.ambient)
            .rotationEffect(.degrees(tilt), anchor: .bottom)
        }
        .aspectRatio(1, contentMode: .fit)
    }

    // MARK: Layers

    private func groundShadow(_ s: CGSize) -> some View {
        Ellipse().fill(ink.opacity(0.12))
            .frame(width: s.width * 0.62, height: s.height * 0.07)
            .blur(radius: s.width * 0.012)
            .at(0.5, 0.965, in: s)
    }

    private func bodyLayer(_ s: CGSize) -> some View {
        let shape = BlobBodyShape(wobble: wobble)
        return shape.fill(skin)
            // time-of-day key light
            .overlay(
                RadialGradient(colors: [lighting.lightColor.opacity(lighting.lightStrength), .clear],
                               center: lighting.lightAnchor, startRadius: 0, endRadius: s.width * 0.8)
                    .clipShape(shape))
            // clay highlight (inner, top-left)
            .overlay(
                shape.stroke(Color.white.opacity(0.6), lineWidth: s.width * 0.045)
                    .blur(radius: s.width * 0.025)
                    .offset(x: -s.width * 0.015, y: -s.height * 0.02)
                    .mask(shape))
            // clay inner shadow (bottom)
            .overlay(
                shape.stroke(ink.opacity(0.16), lineWidth: s.width * 0.06)
                    .blur(radius: s.width * 0.03)
                    .offset(y: s.height * 0.03)
                    .mask(shape))
            .frame(width: s.width, height: s.height)
    }

    // MARK: Face

    private func face(_ s: CGSize) -> some View {
        ZStack {
            ForEach([0.34, 0.66] as [CGFloat], id: \.self) { x in
                eye(x: x, s: s)
            }
            if mood == .sad {
                Path { p in
                    p.move(to: CGPoint(x: 0.27 * s.width, y: 0.45 * s.height))
                    p.addLine(to: CGPoint(x: 0.39 * s.width, y: 0.40 * s.height))
                    p.move(to: CGPoint(x: 0.73 * s.width, y: 0.45 * s.height))
                    p.addLine(to: CGPoint(x: 0.61 * s.width, y: 0.40 * s.height))
                }
                .stroke(ink, style: StrokeStyle(lineWidth: s.width * 0.018, lineCap: .round))
            }
            ForEach([0.22, 0.78] as [CGFloat], id: \.self) { x in
                Ellipse().fill(Theme.Palette.blush.opacity(0.55))
                    .frame(width: s.width * 0.1, height: s.height * 0.06)
                    .blur(radius: s.width * 0.008)
                    .at(x, 0.62, in: s)
            }
            mouth(s)
        }
        .animation(Theme.Motion.soft, value: mood)
    }

    @ViewBuilder
    private func eye(x: CGFloat, s: CGSize) -> some View {
        let ew = s.width * 0.075, eh = s.height * 0.10
        let stroke = StrokeStyle(lineWidth: s.width * 0.024, lineCap: .round)
        switch (mood, eyesClosed) {
        case (.happy, _):
            ArcEye(up: true).stroke(ink, style: stroke)
                .frame(width: ew * 1.3, height: eh * 0.55).at(x, 0.52, in: s)
        case (.sleepy, _), (_, true):
            ArcEye(up: false).stroke(ink, style: stroke)
                .frame(width: ew * 1.3, height: eh * 0.45).at(x, 0.52, in: s)
        default:
            ZStack {
                Ellipse().fill(ink)
                Circle().fill(.white)
                    .frame(width: ew * 0.38)
                    .offset(x: -ew * 0.15, y: -eh * 0.2)
            }
            .frame(width: ew, height: mood == .sad ? eh * 1.1 : eh)
            .at(x, 0.52, in: s)
        }
    }

    private func mouth(_ s: CGSize) -> some View {
        let happy = mood == .happy
        let size = CGSize(width: s.width * (happy ? 0.16 : 0.12),
                          height: s.height * (happy ? 0.05 : 0.04))
        return ZStack {
            MouthShape(mood: mood)
                .fill(mood == .happy || mood == .sleepy ? Theme.Palette.rose : .clear)
            MouthShape(mood: mood)
                .stroke(ink, style: StrokeStyle(lineWidth: s.width * 0.02, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size.width, height: size.height)
        .at(0.5, 0.635, in: s)
    }

    // MARK: Outfits

    private func beret(_ s: CGSize) -> some View {
        let red = Theme.Palette.beretRed
        return ZStack {
            Capsule().fill(red)
                .frame(width: s.width * 0.045, height: s.height * 0.045)
                .offset(y: -s.height * 0.08)
            Ellipse()
                .fill(LinearGradient(colors: [red.opacity(0.85), red], startPoint: .top, endPoint: .bottom))
                .frame(width: s.width * 0.56, height: s.height * 0.17)
                .overlay(
                    Ellipse().fill(.white.opacity(0.18))
                        .frame(width: s.width * 0.28, height: s.height * 0.05)
                        .offset(x: -s.width * 0.06, y: -s.height * 0.035))
                .shadow(color: ink.opacity(0.15), radius: 3, y: 2)
        }
        .rotationEffect(.degrees(mood == .sleepy ? -16 : -8))
        .at(0.46, 0.12, in: s)
        .animation(Theme.Motion.soft, value: mood)
    }

    private func baguette(_ s: CGSize) -> some View {
        let dropped = mood == .sad   // sad blob drops its prop
        return ZStack {
            Capsule()
                .fill(LinearGradient(colors: [Theme.Palette.crust, Theme.Palette.crustDark.opacity(0.9)],
                                     startPoint: .leading, endPoint: .trailing))
            ForEach(0..<3, id: \.self) { i in
                Capsule().fill(Theme.Palette.crustDark.opacity(0.55))
                    .frame(width: s.width * 0.03, height: s.height * 0.08)
                    .rotationEffect(.degrees(-35))
                    .offset(y: (CGFloat(i) - 1) * s.height * 0.14)
            }
        }
        .frame(width: s.width * 0.15, height: s.height * 0.56)
        .rotationEffect(.degrees(dropped ? 78 : 16))
        .at(dropped ? 0.72 : 0.88, dropped ? 0.94 : 0.64, in: s)
        .animation(Theme.Motion.pop, value: mood)
    }

    private func arm(_ s: CGSize) -> some View {
        Circle().fill(skin)
            .overlay(Circle().strokeBorder(ink.opacity(0.12), lineWidth: 1))
            .frame(width: s.width * 0.09)
            .at(0.81, 0.68, in: s)
    }

    private func hachimaki(_ s: CGSize) -> some View {
        ZStack {
            Rectangle().fill(Theme.Palette.cream)
                .overlay(Rectangle().fill(ink.opacity(0.08)).frame(height: 1).offset(y: s.height * 0.04))
                .frame(width: s.width, height: s.height * 0.09)
                .at(0.5, 0.30, in: s)
                .mask(BlobBodyShape(wobble: wobble).frame(width: s.width, height: s.height))
            Circle().fill(Theme.Palette.beretRed)
                .frame(width: s.height * 0.06)
                .at(0.5, 0.30, in: s)
            Capsule().fill(Theme.Palette.cream)
                .frame(width: s.width * 0.06, height: s.height * 0.16)
                .rotationEffect(.degrees(-24))
                .at(0.95, 0.38, in: s)
            Capsule().fill(Theme.Palette.cream)
                .frame(width: s.width * 0.06, height: s.height * 0.14)
                .rotationEffect(.degrees(14))
                .at(0.94, 0.44, in: s)
        }
        .shadow(color: ink.opacity(0.1), radius: 2, y: 1)
    }

    private func hoodie(_ s: CGSize) -> some View {
        let shape = BlobBodyShape(wobble: wobble)
        return ZStack {
            shape.fill(Theme.Palette.rose).mask(HoodieCut())
            Neckline()
                .stroke(ink.opacity(0.22), lineWidth: s.width * 0.022)
                .mask(shape)
            ForEach([0.44, 0.56] as [CGFloat], id: \.self) { x in
                Capsule().fill(Theme.Palette.oat)
                    .frame(width: s.width * 0.018, height: s.height * 0.09)
                    .at(x, 0.75, in: s)
            }
            Text("東京")
                .font(.system(size: s.height * 0.07, weight: .heavy, design: .rounded))
                .foregroundStyle(ink.opacity(0.75))
                .at(0.5, 0.88, in: s)
        }
        .frame(width: s.width, height: s.height)
    }

    private func blanket(_ s: CGSize) -> some View {
        RoundedRectangle(cornerRadius: s.width * 0.08)
            .fill(Theme.Palette.sky)
            .overlay(
                RoundedRectangle(cornerRadius: s.width * 0.07)
                    .strokeBorder(.white.opacity(0.85), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    .padding(5))
            .shadow(color: ink.opacity(0.12), radius: 3, y: 2)
            .frame(width: s.width * 0.78, height: s.height * 0.26)
            .rotationEffect(.degrees(-3))
            .at(0.5, 0.85, in: s)
    }

    // MARK: Handheld props

    @ViewBuilder
    private func propLayer(_ s: CGSize) -> some View {
        let dropped = mood == .sad
        Group {
            switch prop {
            case .none:
                EmptyView()
            case .coffee:
                ZStack {
                    ForEach([-1, 1] as [CGFloat], id: \.self) { side in
                        Capsule().fill(.white.opacity(0.7))
                            .frame(width: s.width * 0.015, height: s.height * 0.07)
                            .offset(x: side * s.width * 0.02, y: -s.height * 0.09)
                    }
                    RoundedRectangle(cornerRadius: s.width * 0.02, style: .continuous)
                        .fill(Theme.Palette.cream)
                        .frame(width: s.width * 0.11, height: s.height * 0.11)
                        .overlay(RoundedRectangle(cornerRadius: s.width * 0.02, style: .continuous)
                            .strokeBorder(ink.opacity(0.2), lineWidth: 1))
                    Circle().strokeBorder(Theme.Palette.cream, lineWidth: 3)
                        .frame(width: s.width * 0.06).offset(x: s.width * 0.07)
                    Rectangle().fill(Theme.Palette.crustDark)
                        .frame(width: s.width * 0.09, height: 3).offset(y: -s.height * 0.03)
                }
            case .book:
                ZStack {
                    RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Theme.Palette.rose)
                        .frame(width: s.width * 0.12, height: s.height * 0.15)
                    Rectangle().fill(Theme.Palette.cream)
                        .frame(width: s.width * 0.08, height: 2).offset(y: -s.height * 0.02)
                    Rectangle().fill(Theme.Palette.cream)
                        .frame(width: s.width * 0.08, height: 2).offset(y: s.height * 0.01)
                }
            case .balloon:
                ZStack {
                    Capsule().fill(ink.opacity(0.4)).frame(width: 1.5, height: s.height * 0.22)
                        .offset(y: s.height * 0.10)
                    Ellipse().fill(Theme.Palette.blush)
                        .frame(width: s.width * 0.13, height: s.height * 0.16)
                        .offset(y: -s.height * 0.08)
                    Ellipse().fill(.white.opacity(0.5))
                        .frame(width: s.width * 0.03, height: s.height * 0.04)
                        .offset(x: -s.width * 0.03, y: -s.height * 0.12)
                }
            }
        }
        .rotationEffect(.degrees(dropped ? 70 : 8))
        .at(dropped ? 0.74 : 0.86, dropped ? 0.93 : 0.62, in: s)
        .animation(Theme.Motion.pop, value: mood)
    }

    // MARK: More outfits

    private func lederhosen(_ s: CGSize) -> some View {
        let shape = BlobBodyShape(wobble: wobble)
        let leather = Color(hex: 0x9C7650), strap = Color(hex: 0x6F8F6B)
        return ZStack {
            shape.fill(leather).mask(HoodieCut())
            ForEach([0.36, 0.64] as [CGFloat], id: \.self) { x in
                Capsule().fill(strap)
                    .frame(width: s.width * 0.05, height: s.height * 0.26)
                    .at(x, 0.62, in: s)
            }
            Capsule().fill(strap)
                .frame(width: s.width * 0.34, height: s.height * 0.035)
                .at(0.5, 0.70, in: s)
            ForEach([0.36, 0.64] as [CGFloat], id: \.self) { x in
                Circle().fill(Theme.Palette.honey).frame(width: s.width * 0.03).at(x, 0.74, in: s)
            }
        }
        .frame(width: s.width, height: s.height)
    }

    private func alpineHat(_ s: CGSize) -> some View {
        let felt = Color(hex: 0x7C8B79)
        return ZStack {
            RoundedRectangle(cornerRadius: s.width * 0.05, style: .continuous).fill(felt)
                .frame(width: s.width * 0.28, height: s.height * 0.12)
                .offset(y: -s.height * 0.06)
            Ellipse().fill(felt.opacity(0.95))
                .frame(width: s.width * 0.46, height: s.height * 0.07)
            Capsule().fill(Theme.Palette.cream)
                .frame(width: s.width * 0.02, height: s.height * 0.10)
                .rotationEffect(.degrees(20))
                .offset(x: s.width * 0.10, y: -s.height * 0.09)
        }
        .rotationEffect(.degrees(-6))
        .at(0.5, 0.13, in: s)
    }

    private func sombrero(_ s: CGSize) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: s.width * 0.07, style: .continuous)
                .fill(LinearGradient(colors: [Theme.Palette.crust, Theme.Palette.crustDark],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: s.width * 0.30, height: s.height * 0.15)
                .offset(y: -s.height * 0.08)
            Rectangle().fill(Theme.Palette.rose)
                .frame(width: s.width * 0.30, height: s.height * 0.025)
                .offset(y: -s.height * 0.045)
            Ellipse()
                .fill(LinearGradient(colors: [Theme.Palette.crust, Theme.Palette.crustDark.opacity(0.9)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: s.width * 0.92, height: s.height * 0.13)
                .overlay(Ellipse()
                    .strokeBorder(Theme.Palette.rose.opacity(0.85),
                                  style: StrokeStyle(lineWidth: 3, dash: [6, 5]))
                    .padding(5))
                .shadow(color: ink.opacity(0.15), radius: 3, y: 2)
        }
        .rotationEffect(.degrees(-5))
        .at(0.5, 0.12, in: s)
    }

    private func luchadorMask(_ s: CGSize) -> some View {
        let shape = BlobBodyShape(wobble: wobble)
        let lilac = Color(hex: 0xC9B8E8)
        return ZStack {
            shape.fill(lilac).mask(MaskBand())
            MaskBand().stroke(Theme.Palette.honey.opacity(0.9), lineWidth: 2).mask(shape)
            SparkleShape().fill(Theme.Palette.honey)
                .frame(width: s.width * 0.1).at(0.5, 0.30, in: s)
            ForEach([0.34, 0.66] as [CGFloat], id: \.self) { x in   // eye holes
                Ellipse().fill(skin)
                    .frame(width: s.width * 0.15, height: s.height * 0.13)
                    .at(x, 0.52, in: s)
            }
        }
        .frame(width: s.width, height: s.height)
    }

    private func starCrown(_ s: CGSize) -> some View {
        ZStack {
            Ellipse()
                .stroke(AngularGradient(colors: [Theme.Palette.rose, Theme.Palette.butter, Theme.Palette.sage,
                                                 Theme.Palette.sky, Color(hex: 0xC9B8E8), Theme.Palette.rose],
                                        center: .center),
                        lineWidth: s.width * 0.028)
                .frame(width: s.width * 0.5, height: s.height * 0.08)
                .rotationEffect(.degrees(-8))
                .shadow(color: Theme.Palette.honey.opacity(0.6), radius: 4)
            SparkleShape().fill(Theme.Palette.honey)
                .frame(width: s.width * 0.07).offset(x: -s.width * 0.26, y: -s.height * 0.02)
            SparkleShape().fill(Theme.Palette.blush)
                .frame(width: s.width * 0.05).offset(x: s.width * 0.28, y: s.height * 0.01)
        }
        .at(0.5, 0.045, in: s)
    }

    // MARK: Effects

    @ViewBuilder
    private func effects(_ s: CGSize) -> some View {
        switch mood {
        case .happy:
            let o = sin(Double(floatPhase) * .pi)
            let lift = -floatPhase * s.height * 0.14
            ZStack {
                SparkleShape().fill(Theme.Palette.honey)
                    .frame(width: s.width * 0.10).at(0.12, 0.30, in: s)
                SparkleShape().fill(Theme.Palette.honey)
                    .frame(width: s.width * 0.07).at(0.90, 0.16, in: s)
                HeartShape().fill(Theme.Palette.blush)
                    .frame(width: s.width * 0.09, height: s.width * 0.08).at(0.80, 0.30, in: s)
            }
            .offset(y: lift)
            .opacity(o)
        case .sad:
            DropShape().fill(Theme.Palette.sky)
                .overlay(DropShape().stroke(ink.opacity(0.2), lineWidth: 1))
                .frame(width: s.width * 0.05, height: s.height * 0.08)
                .at(0.78, 0.36, in: s)
        case .sleepy:
            ZStack {
                Text("z").font(.system(size: s.height * 0.10, weight: .bold, design: .rounded))
                    .at(0.82, 0.24, in: s)
                Text("z").font(.system(size: s.height * 0.07, weight: .bold, design: .rounded))
                    .at(0.90, 0.15, in: s)
            }
            .foregroundStyle(ink.opacity(0.55))
        case .idle:
            EmptyView()
        }
    }
}

// MARK: - Interactive wrapper (app only)

struct BlobView: View {
    var mood: BlobMood = .idle
    var outfit: BlobOutfit = .none
    var skin: Color = Theme.Palette.butter
    var lighting: TimeOfDay = TimeOfDay()
    var prop: BlobProp = .none

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var squish: CGFloat = 0
    @State private var wobble: CGFloat = 0
    @State private var breathe = false
    @State private var blink = false
    @State private var floatPhase: CGFloat = 0
    @State private var tilt: Double = 0

    var body: some View {
        BlobFigure(mood: mood, outfit: outfit, skin: skin, lighting: lighting,
                   eyesClosed: blink, floatPhase: reduceMotion ? 0.55 : floatPhase,
                   wobble: wobble, tilt: tilt, prop: prop)
            .scaleEffect(x: 1 + squish * 0.55,
                         y: (1 - squish) * (breathe ? 1.02 : 1.0),
                         anchor: .bottom)
            .contentShape(Rectangle())
            .onTapGesture { poke() }
            .onAppear {
                if !reduceMotion { withAnimation(Theme.Motion.breathe) { breathe = true } }
                if mood == .happy { celebrate() }
                setTilt(for: mood)
            }
            .onChange(of: mood) { _, new in
                if new == .happy { celebrate() }
                setTilt(for: new)
            }
            .task { await blinkLoop() }
            .accessibilityElement()
            .accessibilityLabel("Your blob")
            .accessibilityHint("Double tap to poke it")
    }

    /// Wrong answers tilt the head; everything is skipped when Reduce Motion is on.
    private func setTilt(for mood: BlobMood) {
        withAnimation(reduceMotion ? nil : Theme.Motion.soft) { tilt = (mood == .sad) ? -7 : 0 }
    }

    @MainActor
    private func poke() {
        Haptics.squish()
        guard !reduceMotion else { return }
        withAnimation(Theme.Motion.squash) { squish = 0.22; wobble = 1 }
        Task {
            try? await Task.sleep(for: .milliseconds(90))
            withAnimation(Theme.Motion.jelly) { squish = 0; wobble = 0 }
        }
    }

    @MainActor
    private func celebrate() {
        Haptics.success()
        guard !reduceMotion else { floatPhase = 0.55; return }
        floatPhase = 0
        withAnimation(.easeOut(duration: 1.4)) { floatPhase = 1 }
        withAnimation(Theme.Motion.pop) { squish = -0.14 }   // little hop
        Task {
            try? await Task.sleep(for: .milliseconds(140))
            withAnimation(Theme.Motion.jelly) { squish = 0 }
        }
    }

    private func blinkLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(Double.random(in: 2.5...5)))
            withAnimation(.easeOut(duration: 0.08)) { blink = true }
            try? await Task.sleep(for: .milliseconds(120))
            withAnimation(.easeOut(duration: 0.08)) { blink = false }
        }
    }
}

// MARK: - Previews

#Preview("Outfits & moods") {
    ScrollView {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 16) {
            ForEach(BlobOutfit.allCases) { o in
                BlobView(mood: .idle, outfit: o)
            }
            ForEach([BlobMood.happy, .sad, .sleepy]) { m in
                BlobView(mood: m, outfit: .frenchBeret)
            }
        }
        .padding()
    }
    .background(Theme.Palette.oat)
}

#Preview("Time of day") {
    ScrollView {
        VStack(spacing: 0) {
            ForEach(TimeOfDay.allCases) { t in
                ZStack {
                    LightingBackdrop(time: t)
                    BlobView(outfit: .hachimaki, lighting: t).padding(40)
                }
                .frame(height: 300).clipped()
            }
        }
    }
}
