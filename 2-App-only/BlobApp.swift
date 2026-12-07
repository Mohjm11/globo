//  BlobApp.swift
//  Local-first launch: age gate -> Terms/Privacy gate -> straight into play. No login at launch.
//  Target membership: App only.

import SwiftUI
import Network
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
                    updatePurchaseAccount()
                    store.reportCloudError = { [coStore] error in
                        coStore.errorMessage = CoParentingError(error).errorDescription
                    }
                    await store.start()                  // Transaction.updates + entitlements
                }
                .onAppear {
                    appState.cloudIdentityDidChange = { [weak appState, store, coStore] account in
                        store.setPurchaseAccount(appState?.purchaseAccount,
                                                 allowsDeviceOnlyPurchases: appState?.allowsDeviceOnlyPro ?? false)
                        coStore.resetIdentity(account)
                    }
                    updatePurchaseAccount()
                    coStore.resetIdentity(appState.account)
                }
                .task(id: appState.purchaseAccount?.signedInAt) {
                    updatePurchaseAccount()
                    await refreshCloud(reconcile: true)
                }
                .onChange(of: appState.allowsDeviceOnlyPro) {
                    updatePurchaseAccount()
                    Task { await store.refreshEntitlements() }
                }
                .task(id: coStore.nextBoundary) {
                    guard let date = coStore.nextBoundary, date > .now else { return }
                    do {
                        try await Task.sleep(for: .seconds(date.timeIntervalSinceNow))
                        await refreshCloud()
                    } catch {}
                }
                .task {
                    await AccountDeletion.recoverCompletedDeletion(app: appState)
                    await appState.refreshAppleCredentialState()
                }
                .task {
                    let monitor = NWPathMonitor()
                    let connectivity = AsyncStream<Bool>(bufferingPolicy: .bufferingNewest(1)) { continuation in
                        monitor.pathUpdateHandler = { continuation.yield($0.status == .satisfied) }
                        continuation.onTermination = { _ in monitor.cancel() }
                        monitor.start(queue: DispatchQueue(label: "app.blob.connectivity"))
                    }
                    var wasOffline = false
                    for await online in connectivity {
                        if online && wasOffline && scenePhase == .active {
                            await AccountDeletion.recoverCompletedDeletion(app: appState)
                            await refreshCloud(reconcile: true)
                        }
                        wasOffline = !online
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        Task {
                            await AccountDeletion.recoverCompletedDeletion(app: appState)
                            await store.refreshEntitlements()
                            await refreshCloud(reconcile: true)
                        }
                    }
                }
                #if canImport(GoogleSignIn)
                .onOpenURL { _ = GIDSignIn.sharedInstance.handle($0) }
                #endif
        }
    }

    private func updatePurchaseAccount() {
        store.setPurchaseAccount(appState.purchaseAccount, allowsDeviceOnlyPurchases: appState.allowsDeviceOnlyPro)
    }

    /// Only does anything when signed in and the cloud is configured.
    private func refreshCloud(reconcile: Bool = false) async {
        guard appState.canUseSocialFeatures, let account = appState.account else { return }
        let currentUser = await SupabaseClient.shared.userID
        guard !Task.isCancelled, appState.account?.signedInAt == account.signedInAt else { return }
        guard let accountID = account.cloudID, currentUser == accountID else {
            if currentUser == nil {
                PushRegistrar.stopLocalDelivery()
                AuthService.signOutGoogle()
                appState.signOut()
            }
            return
        }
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
        let hasSession = await SupabaseClient.shared.isSignedIn
        guard !Task.isCancelled, appState.canUseSocialFeatures, appState.account?.signedInAt == account.signedInAt else { return }
        if hasSession {
            await PushRegistrar.registerIfAuthorized()
        } else {
            PushRegistrar.stopLocalDelivery()
            AuthService.signOutGoogle()
            appState.signOut()
        }
    }
}
