//  ShopView.swift
//  Boutique: spend coins on outfits, see locked Blobo Pro items next to free ones, equip rooms.
//  Target membership: App only.

import SwiftUI

struct ShopView: View {
    /// false when shown as a tab (no Done button).
    var showsDone = true
    @Environment(StoreManager.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var state = SharedStore.load()
    @State private var message: String?
    @State private var showPaywall = false
    private let time = TimeOfDay()

    private var items: [ShopItem] { Catalog.visibleItems(for: state.language) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Label("\(state.coins) coins", systemImage: "star.circle.fill")
                        .font(Theme.Typography.bubble)
                        .foregroundStyle(Theme.Palette.honey)
                    section("Outfits", items.filter { $0.outfit != nil })
                    section("Handheld props", items.filter { $0.prop != nil })
                    section("Rooms", items.filter { $0.room != nil })
                }
                .padding()
            }
            .background(Theme.Palette.oat)
            .foregroundStyle(Theme.Palette.espresso)
            .navigationTitle("Boutique")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsDone { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
            .onAppear { state = SharedStore.load() }
            .sheet(isPresented: $showPaywall) { PaywallView(trigger: .general) }
            .alert("Boutique", isPresented: Binding(get: { message != nil },
                                                    set: { if !$0 { message = nil } })) {
                Button("OK") {}
            } message: { Text(message ?? "") }
        }
    }

    private func section(_ title: String, _ list: [ShopItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(Theme.Typography.title)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(list) { tile($0) }
            }
        }
    }

    private func tile(_ item: ShopItem) -> some View {
        let owned = ShopEngine.isOwned(item, state: state, isPro: store.isPro)
        let equipped = ShopEngine.isEquipped(item, state: state) && owned
        return Button { tap(item) } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoomBackdrop.pastel(time: time, theme: item.room ?? Catalog.effectiveRoom(state, isPro: store.isPro))
                    BlobFigure(mood: .idle,
                               outfit: item.outfit ?? Catalog.effectiveOutfit(state, isPro: store.isPro),
                               skin: Color(hex: state.skinHex), lighting: time,
                               prop: item.prop ?? state.prop)
                        .padding(.horizontal, 18).padding(.top, 10)
                }
                .frame(height: 120)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if item.proOnly && !owned {
                        Image(systemName: "lock.fill").font(.caption).padding(6)
                            .background(Theme.Palette.honey, in: Circle()).padding(6)
                    }
                }
                Text(item.name).font(Theme.Typography.caption).lineLimit(2).multilineTextAlignment(.center)
                Text(status(item, owned: owned, equipped: equipped))
                    .font(Theme.Typography.fine.weight(.bold))
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(equipped ? Theme.Palette.sage : (owned ? Theme.Palette.butter : Theme.Palette.cream),
                                in: Capsule())
            }
            .padding(8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func status(_ item: ShopItem, owned: Bool, equipped: Bool) -> String {
        if equipped { return "Equipped" }
        if owned { return "Equip" }
        if item.proOnly { return "Blobo Pro" }
        return "\(item.price) coins"
    }

    private func tap(_ item: ShopItem) {
        let pro = store.isPro
        if ShopEngine.isOwned(item, state: state, isPro: pro) {
            if ShopEngine.equip(item, isPro: pro) { Haptics.squish() }
            else { message = "Blobo couldn't save your outfit. Try again." }
        } else if item.proOnly {
            showPaywall = true
        } else {
            switch ShopEngine.buy(item, isPro: pro) {
            case .success:
                ShopEngine.equip(item, isPro: pro)
                SoundEngine.shared.play(.coin)
                Haptics.success()
            case .failure(.notEnoughCoins):
                Haptics.wrong()
                message = "You need \(item.price - state.coins) more coins. Answer words to earn them!"
            case .failure(.storageUnavailable):
                message = "Blobo couldn't save your purchase. Try again."
            case .failure:
                break
            }
        }
        state = SharedStore.load()
    }
}
