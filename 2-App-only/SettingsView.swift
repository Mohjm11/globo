//  SettingsView.swift
//  Restore Purchases (Guideline 3.1.1), subscription management, widget frequency, sound/haptics,
//  lazy sign-in for Cloud Backup, legal, and "Delete My Account & All Data" (cloud first, then local).
//  Target membership: App only.

import SwiftUI
import StoreKit
import WidgetKit

private enum SettingsSheet: Identifiable {
    case paywall(PaywallTrigger)
    case signIn(SignInReason)
    case legal(PolicyKind)

    var id: String {
        switch self {
        case .paywall(let t): "paywall-\(t)"
        case .signIn(let r): "signin-\(r)"
        case .legal(let k): "legal-\(k.rawValue)"
        }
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
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var message: String?
    @State private var askInterval = SharedStore.load().askIntervalMinutes
    @State private var shared = SharedStore.load()
    @State private var secondLanguage: AppLanguage = .japanese

    var body: some View {
        NavigationStack {
            Form {
                Section("Blobo Pro") {
                    Button(store.isPro ? "You're on Blobo Pro" : "Upgrade to Pro") { sheet = .paywall(.general) }
                    RestorePurchasesButton(message: $message)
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
                            WidgetCenter.shared.reloadAllTimelines()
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
                                WidgetCenter.shared.reloadAllTimelines()
                                shared = SharedStore.load()
                            }
                        } else {
                            Picker("Language", selection: $secondLanguage) {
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

                if app.socialFeaturesEnabled {
                    Section {
                        Button("Cloud Backup") {
                            if app.account == nil { sheet = .signIn(.cloudBackup) }
                            else { message = "Cloud Backup is coming soon. You're signed in and ready." }
                        }
                        if let account = app.account {
                            LabeledContent("Signed in with", value: account.provider.displayName)
                            Button("Sign out") {
                                Task {
                                    await AuthService.signOutEverywhere()
                                    app.signOut()
                                }
                            }
                        }
                    } header: {
                        Text("Account")
                    } footer: {
                        Text("Accounts are optional. You only sign in for Co-Parenting or Cloud Backup.")
                    }
                }

                Section("Legal") {
                    Button("Terms of Service") { sheet = .legal(.terms) }
                    Button("Privacy Policy") { sheet = .legal(.privacy) }
                }

                Section {
                    Button(deleting ? "Deleting…" : "Delete My Account & All Data", role: .destructive) {
                        confirmDelete = true
                    }
                    .disabled(deleting)
                } footer: {
                    Text("Removes your cloud data (if any), then your blob, progress, consent record and sign-in from this device.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .paywall(let trigger): PaywallView(trigger: trigger)
                case .signIn(let reason): SignInSheet(reason: reason)
                case .legal(let kind): PolicyView(kind: kind)
                }
            }
            .manageSubscriptionsSheet(isPresented: $manageSubscriptions)
            .confirmationDialog("Delete everything?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Everything", role: .destructive) { deleteEverything() }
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
        let language = secondLanguage
        SharedStore.mutate { s in
            s.second = TogetherState(linkID: nil, language: language, name: "Pip",
                                     outfit: language.outfits.first ?? .none, skinHex: 0xB8CDB2,
                                     mode: .detachedSolo)
        }
        WidgetCenter.shared.reloadAllTimelines()
        shared = SharedStore.load()
    }

    private func deleteEverything() {
        deleting = true
        Task {
            do {
                try await AccountDeletion.deleteEverything(app: app)   // cloud first, then local
                dismiss()
            } catch {
                deleting = false
                message = "We couldn't delete your cloud data, so nothing was removed. Check your connection and try again."
            }
        }
    }
}
