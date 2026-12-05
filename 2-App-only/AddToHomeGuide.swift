//  AddToHomeGuide.swift
//  3-step visual "Add to Home Screen" guide, drawn in code.
//  Target membership: App only.

import SwiftUI

struct AddToHomeGuideView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0
    private let titles = ["Touch and hold", "Tap + and find Blobo", "Pick a size, add it"]
    private let captions = [
        "Press an empty spot on your Home Screen until the icons wiggle.",
        "Tap the + button at the top, then search for Blobo.",
        "Choose small, medium or large. Long-press the widget later to pick a theme or which blob it shows.",
    ]

    var body: some View {
        VStack(spacing: 16) {
            Text("Add your blob to your Home Screen").font(Theme.Typography.title).multilineTextAlignment(.center)
            TabView(selection: $step) {
                phone { stepOne }.tag(0)
                phone { stepTwo }.tag(1)
                phone { stepThree }.tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .frame(height: 340)

            Text("\(step + 1). \(titles[step])")
                .font(Theme.Typography.bubble)
            Text(captions[step]).font(Theme.Typography.vocab).multilineTextAlignment(.center)

            Button(step == 2 ? "Done" : "Next") {
                if step == 2 { dismiss() } else { withAnimation(Theme.Motion.soft) { step += 1 } }
            }
            .buttonStyle(PillButtonStyle(fill: Theme.Palette.butter))
        }
        .padding(24)
        .background(Theme.Palette.oat.ignoresSafeArea())
        .foregroundStyle(Theme.Palette.espresso)
    }

    // MARK: Drawings

    private func phone<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 36, style: .continuous).fill(Theme.Palette.cream)
            RoundedRectangle(cornerRadius: 36, style: .continuous).strokeBorder(Theme.Palette.espresso, lineWidth: 5)
            content().padding(22)
        }
        .frame(width: 190, height: 320)
    }

    private var iconGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 12) {
            ForEach(0..<16, id: \.self) { i in
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill([Theme.Palette.sage, Theme.Palette.butter, Theme.Palette.rose, Theme.Palette.sky][i % 4])
                    .aspectRatio(1, contentMode: .fit)
            }
        }
    }

    private var stepOne: some View {
        ZStack {
            iconGrid.opacity(0.7)
            Circle().fill(Theme.Palette.honey.opacity(0.5)).frame(width: 56)
                .overlay(Image(systemName: "hand.point.up.left.fill").font(.title))
        }
    }

    private var stepTwo: some View {
        VStack(spacing: 14) {
            HStack {
                Image(systemName: "plus").font(.headline).padding(8)
                    .background(Theme.Palette.honey, in: Circle())
                Spacer()
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                Text("Blobo").font(Theme.Typography.bubble)
                Spacer()
            }
            .padding(10)
            .background(Theme.Palette.oat, in: Capsule())
            BlobFigure(mood: .happy, outfit: .none).frame(width: 70, height: 70)
            Spacer()
        }
    }

    private var stepThree: some View {
        VStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Theme.Palette.sage.opacity(0.6))
                .overlay(HStack {
                    BlobFigure(mood: .idle, outfit: .none).frame(width: 60, height: 60)
                    VStack(spacing: 4) {
                        ForEach(0..<3, id: \.self) { _ in Capsule().fill(Theme.Palette.cream).frame(height: 12) }
                    }
                }.padding(8))
                .frame(height: 100)
            HStack(spacing: 6) {
                ForEach(["S", "M", "L"], id: \.self) { Text($0).font(Theme.Typography.button)
                    .frame(width: 34, height: 28).background(Theme.Palette.butter, in: Capsule()) }
            }
            Text("Add Widget").font(Theme.Typography.button)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Theme.Palette.honey, in: Capsule())
            Spacer()
        }
    }
}
