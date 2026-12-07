//  AccountAuth.swift
// Lazy provider sign-in and cloud account deletion.

import SwiftUI
import AuthenticationServices
import CryptoKit
#if canImport(GoogleSignIn)
import GoogleSignIn
#endif

// MARK: - Providers

enum AuthError: Error { case cancelled, googleNotConfigured, noPresenter }

extension AuthProvider {
    var displayName: String { self == .apple ? "Apple" : "Google" }
}

struct GoogleLogin {
    let userID: String
    let idToken: String?
}

enum AuthService {
    static var googleAvailable: Bool {
        #if canImport(GoogleSignIn)
        guard let client = Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String,
              client.hasSuffix(".apps.googleusercontent.com") else { return false }
        let schemes = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        let callback = client.split(separator: ".").reversed().joined(separator: ".")
        return schemes?.contains { ($0["CFBundleURLSchemes"] as? [String])?.contains(callback) == true } == true
        #else
        return false
        #endif
    }

    @MainActor
    static func signInWithGoogle() async throws -> GoogleLogin {
        #if canImport(GoogleSignIn)
        guard googleAvailable else { throw AuthError.googleNotConfigured }
        guard let presenter = topViewController() else { throw AuthError.noPresenter }
        do {
            let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: presenter)
            guard let id = result.user.userID else { throw AuthError.googleNotConfigured }
            return GoogleLogin(userID: id, idToken: result.user.idToken?.tokenString)
        } catch {
            if (error as NSError).code == GIDSignInError.canceled.rawValue { throw AuthError.cancelled }
            throw error
        }
        #else
        throw AuthError.googleNotConfigured
        #endif
    }

    @MainActor
    static func completeSignIn(provider: AuthProvider, providerUserID: String,
                               idToken: String?, authCode: String?, displayName: String? = nil, nonce: String? = nil,
                               target: AuthAccount? = nil) async throws -> AuthAccount {
        if let target {
            guard provider != target.provider ||
                  target.providerUserID == nil || target.providerUserID == providerUserID else {
                throw BackendError.accountMismatch
            }
        }
        guard BackendConfig.isConfigured else { throw BackendError.notConfigured }
        guard let idToken, !idToken.isEmpty else { throw BackendError.notSignedIn }
        if provider == .apple && (authCode?.isEmpty != false || nonce == nil) { throw BackendError.appleReauthorization }
        let session = try await SupabaseClient.shared.signIn(provider: provider, idToken: idToken, appleCode: authCode, nonce: nonce,
                                                             expectedUserID: target?.cloudID)
        return AuthAccount(provider: provider, userID: session.userID.uuidString.lowercased(),
                           signedInAt: .now, providerUserID: providerUserID, displayName: displayName)
    }

    @MainActor
    static func signOutGoogle() {
        #if canImport(GoogleSignIn)
        GIDSignIn.sharedInstance.signOut()
        #endif
    }

    @MainActor
    static func signOutEverywhere() async {
        signOutGoogle()
        PushRegistrar.stopLocalDelivery()
        await SupabaseClient.shared.signOut(installation: DeviceInstallation.id)
    }

    @MainActor
    private static func topViewController() -> UIViewController? {
        var top = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}

extension AppState {
    /// Call on launch: if the user revoked the app in Apple ID settings, sign them out.
    func refreshAppleCredentialState() async {
        guard let account, account.provider == .apple else { return }
        guard let appleID = account.providerUserID else { return }
        let state = try? await ASAuthorizationAppleIDProvider().credentialState(forUserID: appleID)
        if (state == .revoked || state == .notFound), self.account?.signedInAt == account.signedInAt {
            signOut()
            await AuthService.signOutEverywhere()
        }
    }
}

// MARK: - Lazy sign-in modal

struct SignInSheet: View {
    var deletionTarget: AuthAccount?
    var reauthorizeApple = false
    var forPurchase = false
    var onSignedIn: () -> Void = {}

    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var errorText: String?
    @State private var appleNonce: String?
    @State private var pendingAppleName: (subject: String, name: String)?

    private let buttonHeight: CGFloat = 52

    var body: some View {
        VStack(spacing: 14) {
            Text(forPurchase ? "Sign in for Blobo Pro" : deletionTarget == nil ? "Sign in to co-parent" : "Verify your account")
                .font(Theme.Typography.title)
            Text(reauthorizeApple ? "Authorize Blobo again with the Apple ID linked to this account."
                 : forPurchase ? "Sign in to purchase or restore Pro for your Blobo account."
                 : deletionTarget == nil ? "Sign in to raise a blob with a friend. Joining an invite is free."
                 : "Sign in with the same account to continue deletion.")
                .font(Theme.Typography.vocab)
                .multilineTextAlignment(.center)

            if reauthorizeApple || deletionTarget?.provider != .google {
                SignInWithAppleButton(.continue) { request in
                    request.requestedScopes = deletionTarget == nil ? [.fullName, .email] : []
                    let nonce = UUID().uuidString.lowercased()
                    appleNonce = nonce
                    request.nonce = SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined()
                } onCompletion: { result in
                    handleApple(result)
                }
                .signInWithAppleButtonStyle(.black)
                .frame(height: buttonHeight)
                .clipShape(Capsule())
                .disabled(working)
            }

            if !reauthorizeApple && AuthService.googleAvailable && deletionTarget?.provider != .apple {
                Button {
                    Task { await google() }
                } label: {
                    HStack(spacing: 8) {
                        // TODO: swap for the official Google "G" asset per Google's branding guidelines.
                        Image(systemName: "g.circle.fill")
                        Text("Continue with Google")
                            .font(.system(size: 17, weight: .semibold))
                    }
                    .foregroundStyle(Theme.Palette.espresso)
                    .frame(maxWidth: .infinity)
                    .frame(height: buttonHeight)
                    .background(.white, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.Palette.espresso.opacity(0.25), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(working)
            }
            if !reauthorizeApple && deletionTarget?.provider == .google && !AuthService.googleAvailable {
                Text("Use a build with Google sign-in to verify this account.")
                    .font(Theme.Typography.caption)
            }

            if working { ProgressView() }

            if let errorText {
                Text(errorText).font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Palette.beretRed)
                    .multilineTextAlignment(.center)
            }

            Button("Not now") { dismiss() }
                .disabled(working)
                .font(Theme.Typography.button)
                .padding(.top, 2)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.Palette.oat.ignoresSafeArea())
        .foregroundStyle(Theme.Palette.espresso)
        .presentationDetents([.medium])
        .interactiveDismissDisabled(working)
    }

    private func handleApple(_ result: Result<ASAuthorization, Error>) {
        guard !working else { return }
        switch result {
        case .success(let auth):
            guard let cred = auth.credential as? ASAuthorizationAppleIDCredential else { return }
            let token = cred.identityToken.flatMap { String(data: $0, encoding: .utf8) }
            let code = cred.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
            if let fullName = cred.fullName {
                let name = PersonNameComponentsFormatter().string(from: fullName)
                if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    pendingAppleName = (cred.user, name)
                }
            }
            let name = pendingAppleName?.subject == cred.user ? pendingAppleName?.name : nil
            let nonce = appleNonce
            appleNonce = nil
            working = true
            Task {
                await finish {
                    try await AuthService.completeSignIn(provider: .apple, providerUserID: cred.user,
                                                         idToken: token, authCode: code, displayName: name, nonce: nonce,
                                                         target: deletionTarget)
                }
            }
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code == .canceled { return }
            errorText = "Sign in with Apple didn't work. Please try again."
        }
    }

    private func google() async {
        guard !working else { return }
        working = true
        do {
            let login = try await AuthService.signInWithGoogle()
            await finish {
                try await AuthService.completeSignIn(provider: .google, providerUserID: login.userID,
                                                     idToken: login.idToken, authCode: nil, target: deletionTarget)
            }
        } catch AuthError.cancelled {
            working = false
        } catch AuthError.googleNotConfigured {
            working = false
            errorText = "Google sign-in isn't set up in this build yet."
        } catch {
            working = false
            errorText = "Google sign-in didn't work. Please try again."
        }
    }

    private func finish(_ work: () async throws -> AuthAccount) async {
        working = true
        defer { working = false }
        do {
            complete(try await work())
        } catch let error as BackendError {
            errorText = error.errorDescription
        } catch {
            errorText = "Sign in didn't work. Please try again."
        }
    }

    private func complete(_ account: AuthAccount) {
        errorText = nil
        if deletionTarget == nil {
            app.signIn(account)
        } else {
            app.cloudIdentityDidChange?(app.account)
        }
        Haptics.success()
        onSignedIn()
        dismiss()
    }
}

// MARK: - Account deletion: cloud first, then local

enum AccountDeletion {
    @MainActor
    static func delete(app: AppState, target: AuthAccount) async throws {
        guard let id = target.cloudID, app.cloudAccount?.cloudID == id else {
            throw BackendError.accountMismatch
        }
        try await SupabaseClient.shared.deleteAccount(userID: id)
        try finish(app: app, id: id)
    }

    @MainActor
    static func recoverCompletedDeletion(app: AppState) async {
        guard let id = app.cloudAccount?.cloudID,
              (try? await SupabaseClient.shared.confirmCompletedDeletion(userID: id)) == true else { return }
        try? finish(app: app, id: id)
    }

    @MainActor
    private static func finish(app: AppState, id: UUID) throws {
        guard app.cloudAccount?.cloudID == id else {
            if app.cloudAccount == nil { return } // The other waiter already finished.
            throw BackendError.accountMismatch
        }
        AuthService.signOutGoogle()
        PushRegistrar.stopLocalDelivery()
        app.eraseEverything()
        SecureStore.delete(SupabaseClient.deletionReceiptKey(id))
    }
}
