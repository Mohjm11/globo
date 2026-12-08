//  Catalog.swift
//  The shop: free starters, coin-priced items, and Blobo Pro VIP items.
//  Pure logic (testable). Target membership: App + Widget.

import Foundation
import WidgetKit

extension BlobOutfit {
    var displayName: String {
        switch self {
        case .none: "Plain"
        case .frenchBeret: "Beret & baguette"
        case .hachimaki: "Hachimaki"
        case .tokyoHoodie: "Tokyo hoodie"
        case .lederhosen: "Lederhosen"
        case .sombrero: "Sombrero"
        case .luchadorMask: "Pastel luchador mask"
        case .starCrown: "Holo star halo"
        }
    }
    /// Included with Blobo Pro only.
    var isVIP: Bool { self == .starCrown }
}

struct ShopItem: Identifiable, Equatable {
    enum Kind: Equatable { case outfit(BlobOutfit), room(RoomTheme), prop(BlobProp) }

    let id: String
    let name: String
    let kind: Kind
    /// Coins. 0 = free starter.
    let price: Int
    /// Included with an active Blobo Pro plan (no coins needed).
    let proOnly: Bool
    /// nil = available for every language.
    let language: AppLanguage?

    var outfit: BlobOutfit? { if case .outfit(let o) = kind { o } else { nil } }
    var room: RoomTheme? { if case .room(let r) = kind { r } else { nil } }
    var prop: BlobProp? { if case .prop(let p) = kind { p } else { nil } }
}

enum ShopError: Error, Equatable { case notEnoughCoins, needsPro, alreadyOwned, storageUnavailable }

enum Catalog {
    static let items: [ShopItem] = [
        // Outfits: free starters
        .init(id: "outfit.none", name: "Plain", kind: .outfit(.none), price: 0, proOnly: false, language: nil),
        .init(id: "outfit.frenchBeret", name: "Beret & baguette", kind: .outfit(.frenchBeret), price: 0, proOnly: false, language: .french),
        .init(id: "outfit.hachimaki", name: "Hachimaki", kind: .outfit(.hachimaki), price: 0, proOnly: false, language: .japanese),
        .init(id: "outfit.lederhosen", name: "Lederhosen", kind: .outfit(.lederhosen), price: 0, proOnly: false, language: .german),
        .init(id: "outfit.sombrero", name: "Sombrero", kind: .outfit(.sombrero), price: 0, proOnly: false, language: .spanishMX),
        // Outfits: coins
        .init(id: "outfit.tokyoHoodie", name: "Tokyo hoodie", kind: .outfit(.tokyoHoodie), price: 120, proOnly: false, language: .japanese),
        .init(id: "outfit.luchadorMask", name: "Pastel luchador mask", kind: .outfit(.luchadorMask), price: 150, proOnly: false, language: .spanishMX),
        // Outfits: Blobo Pro VIP
        .init(id: "outfit.starCrown", name: "Holo star halo", kind: .outfit(.starCrown), price: 0, proOnly: true, language: nil),
        // Handheld props
        .init(id: "prop.none", name: "No prop", kind: .prop(.none), price: 0, proOnly: false, language: nil),
        .init(id: "prop.coffee", name: "Coffee", kind: .prop(.coffee), price: 60, proOnly: false, language: nil),
        .init(id: "prop.book", name: "Book", kind: .prop(.book), price: 80, proOnly: false, language: nil),
        .init(id: "prop.balloon", name: "Balloon", kind: .prop(.balloon), price: 90, proOnly: false, language: nil),
        // Rooms
        .init(id: "room.cozy", name: RoomTheme.cozy.displayName, kind: .room(.cozy), price: 0, proOnly: false, language: nil),
        .init(id: "room.parisianRooftop", name: RoomTheme.parisianRooftop.displayName, kind: .room(.parisianRooftop), price: 0, proOnly: true, language: nil),
        .init(id: "room.tokyoRainyWindow", name: RoomTheme.tokyoRainyWindow.displayName, kind: .room(.tokyoRainyWindow), price: 0, proOnly: true, language: nil),
        .init(id: "room.kyotoGarden", name: RoomTheme.kyotoGarden.displayName, kind: .room(.kyotoGarden), price: 0, proOnly: true, language: nil),
        .init(id: "room.cottagecore", name: RoomTheme.cottagecore.displayName, kind: .room(.cottagecore), price: 0, proOnly: true, language: nil),
    ]

    static func visibleItems(for language: AppLanguage?) -> [ShopItem] {
        items.filter { $0.language == nil || $0.language == language }
    }

    /// If Pro lapses, VIP looks fall back gracefully (nothing is deleted).
    static func effectiveOutfit(_ s: SharedState, isPro: Bool) -> BlobOutfit {
        s.outfit.isVIP && !isPro ? .none : s.outfit
    }
    static func effectiveRoom(_ s: SharedState, isPro: Bool) -> RoomTheme {
        s.roomTheme.isProOnly && !isPro ? .cozy : s.roomTheme
    }
}

enum ShopEngine {
    static func isOwned(_ item: ShopItem, state: SharedState, isPro: Bool) -> Bool {
        if item.proOnly { return isPro }
        return item.price == 0 || state.unlockedItems.contains(item.id)
    }

    static func isEquipped(_ item: ShopItem, state: SharedState) -> Bool {
        switch item.kind {
        case .outfit(let o): state.outfit == o
        case .room(let r): state.roomTheme == r
        case .prop(let p): state.prop == p
        }
    }

    static func buy(_ item: ShopItem, state: inout SharedState, isPro: Bool) -> Result<Void, ShopError> {
        if isOwned(item, state: state, isPro: isPro) { return .failure(.alreadyOwned) }
        if item.proOnly { return .failure(.needsPro) }
        guard state.coins >= item.price else { return .failure(.notEnoughCoins) }
        state.coins -= item.price
        state.unlockedItems.insert(item.id)
        return .success(())
    }

    @discardableResult
    static func equip(_ item: ShopItem, state: inout SharedState, isPro: Bool) -> Bool {
        guard isOwned(item, state: state, isPro: isPro) else { return false }
        switch item.kind {
        case .outfit(let o): state.outfit = o
        case .room(let r): state.roomTheme = r
        case .prop(let p): state.prop = p
        }
        return true
    }

    // Persisting wrappers (app UI)
    static func buyAndEquip(_ item: ShopItem, isPro: Bool) -> Result<Void, ShopError> {
        var result: Result<Void, ShopError> = .failure(.alreadyOwned)
        guard SharedStore.mutate({ state in
            result = buy(item, state: &state, isPro: isPro)
            if case .success = result { equip(item, state: &state, isPro: isPro) }
        }) != nil else {
            return .failure(.storageUnavailable)
        }
        if case .success = result { WidgetRefresh.request() }
        return result
    }

    @discardableResult
    static func equip(_ item: ShopItem, isPro: Bool) -> Bool {
        var ok = false
        guard SharedStore.mutate({ ok = equip(item, state: &$0, isPro: isPro) }) != nil else { return false }
        WidgetRefresh.request()
        return ok
    }
}
