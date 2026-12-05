//  BlobApp.swift
//  Local-first launch: age gate -> Terms/Privacy gate -> straight into play. No login at launch.
//  Target membership: App only.

import SwiftUI
#if canImport(GoogleSignIn)
import GoogleSignIn
#endif

@main
struct BlobApp: App {
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var pushDelegate
    @State private var appState = DemoSeed.isOn ? DemoSeed.makeAppState() : AppState()
    @State private var store = StoreManager()
    @State private var coStore = CoParentingStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appState)
                .environment(store)
                .environment(coStore)
                .task {
                    await store.start()                  // Transaction.updates + entitlements
                    await refreshCloud()
                }
                .task { await appState.refreshAppleCredentialState() }
                .onChange(of: scenePhase) { _, phase in
                    // Keep the widget's Pro flag and the Co-Parenting state fresh.
                    if phase == .active {
                        Task {
                            await store.refreshEntitlements()
                            await refreshCloud()
                        }
                    }
                }
                #if canImport(GoogleSignIn)
                .onOpenURL { _ = GIDSignIn.sharedInstance.handle($0) }
                #endif
        }
    }

    /// Only does anything when signed in and the cloud is configured.
    private func refreshCloud() async {
        guard appState.account != nil else { return }
        await coStore.refresh(account: appState.account)
        await coStore.publishEntitlement(store: store)   // host Pro status/revocations -> guest access
        await PushRegistrar.registerIfAuthorized()
    }
}
