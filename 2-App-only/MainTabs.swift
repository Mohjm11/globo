//  MainTabs.swift
//  The four cozy tabs: Living Room, Boutique, Passport, Share Studio.
//  Target membership: App only.

import SwiftUI

struct MainTabs: View {
    @Environment(AppState.self) private var app
    /// `-tab 2` on launch opens a specific tab (used for screenshots).
    @State private var selection = UserDefaults.standard.integer(forKey: "tab")

    var body: some View {
        TabView(selection: $selection) {
            LivingRoomView()
                .tabItem { Label("Living Room", systemImage: "house.fill") }
                .tag(0)
            ShopView(showsDone: false)
                .tabItem { Label("Boutique", systemImage: "tshirt.fill") }
                .tag(1)
            PassportView()
                .tabItem { Label("Passport", systemImage: "book.closed.fill") }
                .tag(2)
            if app.canUseSocialFeatures {
                ShareStudioView()
                    .tabItem { Label("Share", systemImage: "camera.fill") }
                    .tag(3)
            }
        }
        .tint(Theme.Palette.espresso)
        .onChange(of: app.canUseSocialFeatures, initial: true) { _, allowed in
            if !allowed && selection == 3 { selection = 0 }
        }
    }
}
