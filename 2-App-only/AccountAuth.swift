//  AccountAuth.swift
//  Lazy sign-in: nothing asks for an account at launch. The modal appears only when the user taps
//  Co-Parenting or Cloud Backup. Sign in with Apple and Continue with Google are shown with identical
//  size, shape and prominence (Apple Guideline 4.8). Tokens are exchanged with Supabase so iOS and Android
//  friends share one account system. Also: account deletion that wipes cloud data first, then local data.
//  Target membership: App only.
//
//  Google setup: add Swift package https://github.com/google/GoogleSignIn-iOS, put your iOS OAuth client ID
//  in Info.plist as GIDClientID, and add the reversed client ID as a URL scheme. Until then the Google button
//  explains it isn't set up (the file compiles either way thanks to canImport).

import SwiftUI
import AuthenticationServices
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
    @MainActor
    static func signInWithGoogle() async throws -> GoogleLogin {
        #if canImport(GoogleSignIn)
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

    /// Exchanges the provider token for a cloud session. If the cloud isn't configured the account is
    /// local-only (fine for solo play; Co-Parenting needs the cloud).
    @MainActor
    static func completeSignIn(provider: AuthProvider, providerUserID: String,
                               idToken: String?, authCode: String?) async throws -> AuthAccount {
        guard BackendConfig.isConfigured, let idToken else {
            return AuthAccount(provider: provider, userID: providerUserID, signedInAt: .now,
                               providerUserID: providerUserID)
        }
        let session = try await SupabaseClient.shared.signIn(provider: provider, idToken: idToken)
        if provider == .apple, let authCode {
            // The one-time code lets the server revoke the Apple token if the user deletes their account.
            _ = try? await SupabaseClient.shared.invoke("apple-link", ["authorization_code": authCode])
        }
        return AuthAccount(provider: provider, userID: session.userID.uuidString.lowercased(),
                           signedInAt: .now, providerUserID: providerUserID)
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
        await SupabaseClient.shared.signOut()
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
        let appleID = account.providerUserID ?? account.userID
        let state = try? await ASAuthorizationAppleIDProvider().credentialState(forUserID: appleID)
        if state == .revoked || state == .notFound {
            await AuthService.signOutEverywhere()
            signOut()
        }
    }
}

// MARK: - Lazy sign-in modal

enum SignInReason {
    case coParenting, cloudBackup

    var title: String {
        switch self {
        case .coParenting: "Sign in to co-parent"
        case .cloudBackup: "Sign in to back up"
        }
    }
    var message: String {
        switch self {
        case .coParenting:
            "Sign in once to raise a blob with a friend, on iPhone or Android. Joining a friend's invite is always free."
        case .cloudBackup:
            "Sign in to keep your blob safe in the cloud."
        }
    }
}

struct SignInSheet: View {
    let reason: SignInReason
    var onSignedIn: () -> Void = {}

    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var errorText: String?

    private let buttonHeight: CGFloat = 52

    var body: some View {
        VStack(spacing: 14) {
            Text(reason.title).font(Theme.Typography.title)
            Text(reason.message)
                .font(Theme.Typography.vocab)
                .multilineTextAlignment(.center)
            Text("We only keep a sign-in ID, never your name or email.")
                .font(Theme.Typography.caption)
                .opacity(0.7)

            // Equal size, shape and prominence.
            SignInWithAppleButton(.continue) { request in
                request.requestedScopes = []   // data minimization
            } onCompletion: { result in
                handleApple(result)
            }
            .signInWithAppleButtonStyle(.black)
            .frame(height: buttonHeight)
            .clipShape(Capsule())
            .disabled(working)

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

            if working { ProgressView() }

            if let errorText {
                Text(errorText).font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Palette.beretRed)
                    .multilineTextAlignment(.center)
            }

            Button("Not now") { dismiss() }
                .font(Theme.Typography.button)
                .padding(.top, 2)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.Palette.oat.ignoresSafeArea())
        .foregroundStyle(Theme.Palette.espresso)
        .presentationDetents([.medium])
    }

    private func handleApple(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let auth):
            guard let cred = auth.credential as? ASAuthorizationAppleIDCredential else { return }
            let token = cred.identityToken.flatMap { String(data: $0, encoding: .utf8) }
            let code = cred.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
            Task {
                await finish {
                    try await AuthService.completeSignIn(provider: .apple, providerUserID: cred.user,
                                                         idToken: token, authCode: code)
                }
            }
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code == .canceled { return }
            errorText = "Sign in with Apple didn't work. Please try again."
        }
    }

    private func google() async {
        working = true
        do {
            let login = try await AuthService.signInWithGoogle()
            working = false
            await finish {
                try await AuthService.completeSignIn(provider: .google, providerUserID: login.userID,
                                                     idToken: login.idToken, authCode: nil)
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
        app.signIn(account)
        Haptics.success()
        onSignedIn()
        dismiss()
    }
}

// MARK: - Account deletion: cloud first, then local

/// Deletes everything in the cloud: Co-Parenting links and shared blobs, device tokens, the auth user,
/// and (server-side) revokes the Sign in with Apple token. Local-only accounts have nothing to delete.
struct SupabaseCloudDataService: CloudDataService {
    func deleteAllUserData(account: AuthAccount?) async throws {
        guard BackendConfig.isConfigured, account != nil else { return }
        guard await SupabaseClient.shared.isSignedIn else { return }
        try await SupabaseClient.shared.invoke("delete-account")
        await SupabaseClient.shared.clearSession()
    }
}

protocol CloudDataService {
    func deleteAllUserData(account: AuthAccount?) async throws
}

struct NoCloudDataService: CloudDataService {
    func deleteAllUserData(account: AuthAccount?) async throws {}
}

enum AccountDeletion {
    static var cloud: CloudDataService = SupabaseCloudDataService()

    /// Cloud data goes first. If that fails we throw WITHOUT touching local data, so the user can retry
    /// and is never left with orphaned cloud records they can no longer reach.
    @MainActor
    static func deleteEverything(app: AppState) async throws {
        try await cloud.deleteAllUserData(account: app.account)
        AuthService.signOutGoogle()
        app.eraseEverything()
    }
}
