//  ShareCardView.swift
//  Share Studio: renders a Polaroid card or a wallpaper with ImageRenderer, then ShareLink
//  (system share sheet includes Instagram, TikTok, Messages, Photos...). Subtle watermark.
//  Target membership: App only.

import SwiftUI

struct ShareCardView: View {
    enum Style: String, CaseIterable, Identifiable {
        case polaroid = "Polaroid", wallpaper = "Wallpaper"
        var id: String { rawValue }
        var size: CGSize { self == .polaroid ? CGSize(width: 360, height: 450) : CGSize(width: 390, height: 844) }
    }

    let state: SharedState
    let isPro: Bool
    let style: Style
    let time: TimeOfDay

    private var room: RoomTheme { Catalog.effectiveRoom(state, isPro: isPro) }
    private var outfit: BlobOutfit { Catalog.effectiveOutfit(state, isPro: isPro) }
    private var skin: Color { Color(hex: state.skinHex) }

    var body: some View {
        switch style {
        case .polaroid: polaroid
        case .wallpaper: wallpaper
        }
    }

    private var polaroid: some View {
        VStack(spacing: 10) {
            ZStack {
                RoomBackdrop.pastel(time: time, theme: room)
                BlobFigure(mood: .happy, outfit: outfit, skin: skin, lighting: time, prop: state.prop)
                    .padding(.horizontal, 40).padding(.top, 24)
            }
            .frame(height: 340)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            Text("\(state.blobName) · \(state.streak)-day streak")
                .font(Theme.Typography.title)
                .foregroundStyle(Theme.Palette.espresso)
            Text("made with Blobo")
                .font(Theme.Typography.fine)
                .foregroundStyle(Theme.Palette.espresso.opacity(0.45))
        }
        .padding(14)
        .frame(width: style.size.width, height: style.size.height)
        .background(Theme.Palette.cream)
    }

    private var wallpaper: some View {
        ZStack {
            RoomBackdrop.pastel(time: time, theme: room)
            VStack(spacing: 14) {
                Spacer()
                BlobFigure(mood: .happy, outfit: outfit, skin: skin, lighting: time, prop: state.prop)
                    .frame(width: 280, height: 280)
                Text(state.blobName)
                    .font(Theme.Typography.display)
                Label("\(state.streak)-day streak", systemImage: "flame.fill")
                    .font(Theme.Typography.bubble)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                Spacer()
                Text("made with Blobo")
                    .font(Theme.Typography.fine)
                    .opacity(0.45)
            }
            .foregroundStyle(time.textColor)
            .padding(.bottom, 24)
        }
        .frame(width: style.size.width, height: style.size.height)
    }
}

struct ShareStudioView: View {
    @Environment(AppState.self) private var app
    @Environment(StoreManager.self) private var store
    @State private var state = SharedStore.load()
    @State private var style: ShareCardView.Style = .polaroid
    @State private var image: Image?
    @State private var renderedStyle: ShareCardView.Style?
    private let time = TimeOfDay()

    private var card: ShareCardView {
        ShareCardView(state: state, isPro: store.isPro, style: style, time: time)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Picker("Style", selection: $style) {
                    ForEach(ShareCardView.Style.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                let scale: CGFloat = style == .polaroid ? 0.9 : 0.5
                card
                    .scaleEffect(scale)
                    .frame(width: style.size.width * scale, height: style.size.height * scale)
                    .shadow(color: Theme.Palette.espresso.opacity(0.15), radius: 10, y: 6)

                if app.canUseSocialFeatures {
                    if renderedStyle != style {
                        LoadingSkeleton(label: "Preparing share image") {
                            Capsule().frame(height: 44)
                        }
                    } else if let image {
                        ShareLink(item: image, preview: SharePreview("My blob", image: image)) {
                            Label("Share to TikTok, Instagram and more", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PillButtonStyle(fill: Theme.Palette.butter))
                    } else {
                        Button("Retry preparing share image", action: render)
                            .buttonStyle(PillButtonStyle(fill: Theme.Palette.butter))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding()
            .background(Theme.Palette.oat)
            .foregroundStyle(Theme.Palette.espresso)
            .navigationTitle("Share Studio")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: style) {
                state = SharedStore.load()
                render()
            }
        }
    }

    @MainActor
    private func render() {
        guard app.canUseSocialFeatures else { return }
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3   // 1080 px wide
        image = renderer.uiImage.map { Image(uiImage: $0) }
        renderedStyle = style
    }
}
