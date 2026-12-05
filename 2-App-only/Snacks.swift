//  Snacks.swift
//  Cultural snacks to feed the blob, drawn 100% in code (no assets).
//  Target membership: App only.

import SwiftUI

enum Snack: String, CaseIterable, Identifiable {
    case croissant, macaron, onigiri, dango, pretzel, gingerbread, taco, concha
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .croissant: "Croissant"
        case .macaron: "Macaron"
        case .onigiri: "Onigiri"
        case .dango: "Dango"
        case .pretzel: "Pretzel"
        case .gingerbread: "Gingerbread heart"
        case .taco: "Taco"
        case .concha: "Concha"
        }
    }
}

extension AppLanguage {
    var snacks: [Snack] {
        switch self {
        case .french: [.croissant, .macaron]
        case .japanese: [.onigiri, .dango]
        case .german: [.pretzel, .gingerbread]
        case .spanishMX: [.taco, .concha]
        }
    }
}

struct SnackView: View {
    let snack: Snack
    var size: CGFloat = 54

    private let ink = Theme.Palette.espresso

    var body: some View {
        ZStack { art }
            .frame(width: size, height: size)
            .shadow(color: ink.opacity(0.15), radius: 3, y: 2)
            .accessibilityLabel(snack.displayName)
    }

    @ViewBuilder
    private var art: some View {
        let s = size
        switch snack {
        case .croissant:
            ZStack {
                ForEach(0..<5, id: \.self) { i in
                    let k = CGFloat(i - 2)
                    Capsule()
                        .fill(LinearGradient(colors: [Theme.Palette.crust, Theme.Palette.crustDark],
                                             startPoint: .top, endPoint: .bottom))
                        .frame(width: s * 0.34, height: s * (0.26 - abs(k) * 0.03))
                        .rotationEffect(.degrees(Double(k) * 24))
                        .offset(x: k * s * 0.16, y: abs(k) * s * 0.06)
                }
            }
        case .macaron:
            VStack(spacing: -s * 0.04) {
                Ellipse().fill(Theme.Palette.rose).frame(width: s * 0.8, height: s * 0.28)
                Capsule().fill(Theme.Palette.cream).frame(width: s * 0.7, height: s * 0.1)
                Ellipse().fill(Theme.Palette.rose).frame(width: s * 0.8, height: s * 0.28)
            }
        case .onigiri:
            let tri = Path { p in
                p.move(to: CGPoint(x: s * 0.5, y: s * 0.14))
                p.addLine(to: CGPoint(x: s * 0.88, y: s * 0.80))
                p.addLine(to: CGPoint(x: s * 0.12, y: s * 0.80))
                p.closeSubpath()
            }
            ZStack {
                tri.fill(Theme.Palette.cream)
                tri.stroke(Theme.Palette.cream, style: StrokeStyle(lineWidth: s * 0.14, lineJoin: .round))
                RoundedRectangle(cornerRadius: 3).fill(ink)
                    .frame(width: s * 0.34, height: s * 0.22).offset(y: s * 0.22)
            }
        case .dango:
            ZStack {
                Capsule().fill(Theme.Palette.crustDark).frame(width: s * 0.05, height: s * 0.9)
                VStack(spacing: -s * 0.02) {
                    Circle().fill(Theme.Palette.rose).frame(width: s * 0.26)
                    Circle().fill(Theme.Palette.cream).frame(width: s * 0.26)
                    Circle().fill(Theme.Palette.sage).frame(width: s * 0.26)
                }
            }
        case .pretzel:
            ZStack {
                Circle().stroke(Theme.Palette.crustDark, lineWidth: s * 0.09)
                    .frame(width: s * 0.36).offset(x: -s * 0.15, y: -s * 0.1)
                Circle().stroke(Theme.Palette.crustDark, lineWidth: s * 0.09)
                    .frame(width: s * 0.36).offset(x: s * 0.15, y: -s * 0.1)
                Ellipse().trim(from: 0, to: 0.5).stroke(Theme.Palette.crustDark, lineWidth: s * 0.09)
                    .frame(width: s * 0.6, height: s * 0.5).offset(y: s * 0.04)
            }
        case .gingerbread:
            ZStack {
                HeartShape().fill(Color(hex: 0x9C6B45)).frame(width: s * 0.8, height: s * 0.74)
                HeartShape().stroke(Theme.Palette.cream, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                    .frame(width: s * 0.62, height: s * 0.56)
            }
        case .taco:
            ZStack {
                Circle().trim(from: 0, to: 0.5).fill(Color(hex: 0xF0C36B))
                    .frame(width: s * 0.9, height: s * 0.9).offset(y: -s * 0.2)
                Capsule().fill(Theme.Palette.sage).frame(width: s * 0.7, height: s * 0.1).offset(y: -s * 0.18)
                Circle().fill(Theme.Palette.beretRed).frame(width: s * 0.1).offset(x: -s * 0.12, y: -s * 0.1)
                Circle().fill(Theme.Palette.beretRed).frame(width: s * 0.1).offset(x: s * 0.14, y: -s * 0.08)
            }
        case .concha:
            ZStack {
                Circle().fill(Theme.Palette.rose)
                ForEach(0..<3, id: \.self) { i in
                    Capsule().fill(Theme.Palette.cream.opacity(0.75))
                        .frame(width: s * 0.05, height: s * 0.8)
                        .rotationEffect(.degrees(Double(i - 1) * 30))
                }
            }
            .clipShape(Circle())
            .frame(width: s * 0.8, height: s * 0.8)
        }
    }
}
