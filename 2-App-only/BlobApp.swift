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
                    store.cloudAccount = { [appState] in
                        appState.canUseSocialFeatures ? appState.account : nil
                    }
                    store.reportCloudError = { [coStore] error in
                        coStore.errorMessage = CoParentingError(error).errorDescription
                    }
                    await store.start()                  // Transaction.updates + entitlements
                }
                .onAppear {
                    appState.cloudIdentityDidChange = { [coStore] account in coStore.resetIdentity(account) }
                    coStore.resetIdentity(appState.account)
                }
                .task(id: appState.canUseSocialFeatures ? appState.account?.signedInAt : nil) {
                    await refreshCloud(reconcile: true)
                }
                .task(id: coStore.nextBoundary) {
                    guard let date = coStore.nextBoundary, date > .now else { return }
                    do {
                        try await Task.sleep(for: .seconds(date.timeIntervalSinceNow))
                        await refreshCloud()
                    } catch {}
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
    private func refreshCloud(reconcile: Bool = false) async {
        guard appState.canUseSocialFeatures, let account = appState.account else { return }
        if reconcile {
            do {
                try await store.reconcilePurchases(userID: account.userID)
            } catch {
                if !Task.isCancelled, appState.account?.signedInAt == account.signedInAt {
                    coStore.errorMessage = CoParentingError(error).errorDescription
                }
            }
        }
        guard !Task.isCancelled, appState.canUseSocialFeatures, appState.account?.signedInAt == account.signedInAt else { return }
        await coStore.refresh(account: account)
        if !Task.isCancelled, appState.canUseSocialFeatures, appState.account?.signedInAt == account.signedInAt {
            await PushRegistrar.registerIfAuthorized()
        }
    }
}
