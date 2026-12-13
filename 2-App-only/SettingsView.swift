//  SettingsView.swift
//  Restore Purchases (Guideline 3.1.1), subscription management, widget frequency, sound/haptics,
//  account controls, legal, local reset and cloud account deletion.
//  Target membership: App only.

import SwiftUI
import StoreKit
import WidgetKit

private enum SettingsSheet: Identifiable {
    case paywall(PaywallTrigger)
    case legal(PolicyKind)

    var id: String {
        switch self {
        case .paywall(let t): "paywall-\(t)"
        case .legal(let k): "legal-\(k.rawValue)"
        }
    }
}

extension SharedState {
    func secondBlobLanguage(preferred: AppLanguage) -> AppLanguage {
        preferred == language ? (language == .japanese ? .french : .japanese) : preferred
    }
}

struct SettingsView: View {
    @Environment(AppState.self) private var app
    @Environment(StoreManager.self) private var store
    @Environment(\.dismiss) private var dismiss

    @AppStorage("soundEnabled") private var soundEnabled = true
    @AppStorage("hapticsEnabled") private var hapticsEnabled = true
    @AppStorage("speakEnabled") private var speakEnabled = true

    @State private var sheet: SettingsSheet?
    @State private var manageSubscriptions = false
    @State private var confirmErase = false
    @State private var reauthorize = false
    @State private var reauthorizeApple = false
    @State private var retryDeletion = false
    @State private var deletionTarget: AuthAccount?
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var message: String?
    @State private var askInterval = SharedStore.load().askIntervalMinutes
    @State private var shared = SharedStore.load()
    @State private var preferredLanguage: AppLanguage = .japanese

    private var secondLanguage: Binding<AppLanguage> {
        Binding(get: { shared.secondBlobLanguage(preferred: preferredLanguage) },
                set: { preferredLanguage = $0 })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Blobo Pro") {
                    RestorePurchasesButton(message: $message)
                    Button(store.isPro ? "You're on Blobo Pro" : "Upgrade to Pro") { sheet = .paywall(.general) }
                    Button("Manage subscription") { manageSubscriptions = true }
                }

                Section {
                    if store.isPro {
                        Picker("Ask me every", selection: $askInterval) {
                            Text("15 minutes").tag(15)
                            Text("1 hour").tag(60)
                            Text("3 hours").tag(180)
                        }
                        .onChange(of: askInterval) { _, new in
                            SharedStore.mutate { $0.askIntervalMinutes = new }
                            WidgetRefresh.request()
                        }
                    } else {
                        Button("Custom frequency (Pro)") { sheet = .paywall(.widgetFrequency) }
                    }
                } header: {
                    Text("Widget")
                } footer: {
                    Text("Free: 3 new words a day. Pick Light, Dark or Pastel by long-pressing your widget > Edit Widget. iOS decides exactly when widgets refresh, so timing is best-effort.")
                }

                Section("Sound & touch") {
                    Toggle("Sounds", isOn: $soundEnabled)
                    Toggle("Haptics", isOn: $hapticsEnabled)
                    if store.isPro {
                        Toggle("Say words aloud", isOn: $speakEnabled)
                    } else {
                        Button("Pronunciation on tap (Pro)") { sheet = .paywall(.general) }
                    }
                }

                Section {
                    if store.isPro {
                        if let second = shared.second {
                            LabeledContent("Second blob", value: "\(second.name) · \(second.language.displayName)")
                            Button("Remove second blob", role: .destructive) {
                                SharedStore.mutate { $0.second = nil }
                                WidgetRefresh.request()
                                shared = SharedStore.load()
                            }
                        } else {
                            Picker("Language", selection: secondLanguage) {
                                ForEach(AppLanguage.allCases.filter { $0 != shared.language }) {
                                    Text($0.displayName).tag($0)
                                }
                            }
                            Button("Create second blob") { createSecondBlob() }
                        }
                    } else {
                        Button("Add another language (Pro)") { sheet = .paywall(.moreLanguages) }
                    }
                } header: {
                    Text("Languages")
                } footer: {
                    Text("Add another Blobo widget, long-press it > Edit Widget > Blob, and pick which blob it shows.")
                }

                if app.socialFeaturesEnabled, let account = app.account {
                    Section("Account") {
                        LabeledContent("Signed in with", value: account.provider.displayName)
                        if let name = account.displayName { LabeledContent("Name", value: name) }
                        Button("Sign out") {
                            Task {
                                app.signOut()
                                await AuthService.signOutEverywhere()
                            }
                        }
                        .disabled(deleting)
                    }
                }

                Section("Legal") {
                    Button("Terms of Service") { sheet = .legal(.terms) }
                    Button("Privacy Policy") { sheet = .legal(.privacy) }
                }

                Section {
                    Button("Erase Local Data", role: .destructive) { confirmErase = true }
                        .disabled(deleting)
                    if let target = app.cloudAccount {
                        Button(deleting ? "Deleting…" : "Delete Account", role: .destructive) {
                            deletionTarget = target
                            confirmDelete = true
                        }
                        .disabled(deleting)
                    }
                } footer: {
                    Text("Erasing local data resets this device. Delete Account also removes your cloud account.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(deleting) } }
            .interactiveDismissDisabled(deleting)
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .paywall(let trigger): PaywallView(trigger: trigger)
                case .legal(let kind): PolicyView(kind: kind)
                }
            }
            .manageSubscriptionsSheet(isPresented: $manageSubscriptions)
            .sheet(isPresented: $reauthorize, onDismiss: {
                guard retryDeletion else { return }
                retryDeletion = false
                deleteAccount()
            }) {
                SignInSheet(deletionTarget: deletionTarget, reauthorizeApple: reauthorizeApple) { retryDeletion = true }
            }
            .confirmationDialog("Erase local data?", isPresented: $confirmErase, titleVisibility: .visible) {
                Button("Erase Local Data", role: .destructive) {
                    app.eraseEverything(keepCloudAccount: true)
                    WidgetRefresh.request()
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete your account?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Account", role: .destructive) { deleteAccount() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This can't be undone. An active subscription isn't canceled automatically; manage it in your Apple ID settings.")
            }
            .alert("Blobo", isPresented: Binding(get: { message != nil },
                                                set: { if !$0 { message = nil } })) {
                Button("OK") {}
            } message: { Text(message ?? "") }
        }
    }

    private func createSecondBlob() {
        let language = secondLanguage.wrappedValue
        SharedStore.mutate { s in
            guard s.language != language, s.second == nil else { return }
            s.second = TogetherState(linkID: nil, language: language, name: "Pip",
                                     outfit: language.outfits.first ?? .none, skinHex: 0xB8CDB2,
                                     mode: .detachedSolo)
        }
        WidgetRefresh.request()
        shared = SharedStore.load()
    }

    private func deleteAccount() {
        guard let target = deletionTarget, !deleting else { return }
        deleting = true
        Task {
            defer { deleting = false }
            do {
                try await AccountDeletion.delete(app: app, target: target)
                WidgetRefresh.request()
                dismiss()
            } catch BackendError.reauthenticate {
                reauthorizeApple = target.provider == .apple
                reauthorize = true
            } catch BackendError.appleReauthorization {
                reauthorizeApple = true
                reauthorize = true
            } catch {
                switch error as? BackendError {
                case .server("apple_revoked_account_deletion_pending"):
                    message = "Apple access was revoked. Account deletion is still pending. Try again to finish."
                case .server("account_deletion_retry"):
                    message = "Account deletion couldn't be confirmed. Try again to finish."
                default:
                    message = (error as? BackendError)?.errorDescription ?? "Account deletion couldn't be confirmed. Try again."
                }
            }
        }
    }
}
