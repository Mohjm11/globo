//  SupabaseClient.swift
//  Tiny REST client for Supabase (no SDK, no dependencies): token exchange, PostgREST RPC/select,
//  edge functions. Session lives in the Keychain and refreshes automatically.
//  Target membership: App only.

import Foundation
import Security

enum BackendError: Error, LocalizedError, Equatable {
    case notConfigured, notSignedIn, reauthenticate, appleReauthorization, accountMismatch
    case server(String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: "The cloud service isn't set up in this build yet."
        case .notSignedIn: "Please sign in first."
        case .reauthenticate: "Sign in again with the account you want to delete."
        case .appleReauthorization: "Authorize Blobo with Apple again to delete this account."
        case .accountMismatch: "Use the same account you originally signed in with."
        case .server(let m): m
        case .network(let m): "Network problem: \(m)"
        }
    }
}

struct SupabaseSession: Codable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var userID: UUID
}

enum SecureStore {
    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.blob.secure",
         kSecAttrAccount as String: key]
    }

    static func get(_ key: String) -> Data? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    static func set(_ data: Data, for key: String) {
        delete(key)
        var q = query(key)
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    static func delete(_ key: String) {
        SecItemDelete(query(key) as CFDictionary)
    }
}

enum SupabaseDates {
    static func parse(_ s: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFraction.date(from: s) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let d = plain.date(from: s) { return d }
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        day.timeZone = TimeZone(identifier: "UTC")
        day.locale = Locale(identifier: "en_US_POSIX")
        return day.date(from: s)
    }

    static func string(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "UTC")
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: date)
    }
}

extension JSONDecoder {
    /// snake_case keys + Postgres timestamps/dates.
    static let supabase: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { decoder in
            let s = try decoder.singleValueContainer().decode(String.self)
            if let date = SupabaseDates.parse(s) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Bad date: \(s)"))
        }
        return d
    }()
}

actor SupabaseClient {
    static let shared = SupabaseClient()
    @TaskLocal static var expectedUserID: UUID?
    private static let sessionKey = "supabase.session"
    private var session: SupabaseSession?
    private(set) var generation: UInt64 = 0
    private var refreshTask: Task<SupabaseSession, Error>?

    init() {
        if let data = SecureStore.get(Self.sessionKey) {
            session = try? JSONDecoder().decode(SupabaseSession.self, from: data)
        }
    }

    var isSignedIn: Bool { session != nil }
    var userID: UUID? { session?.userID }

    // MARK: Auth

    /// Stage the provider session until identity validation and Apple linking both succeed.
    func signIn(provider: AuthProvider, idToken: String, appleCode: String?, expectedUserID: UUID?) async throws -> SupabaseSession {
        invalidateGeneration()
        let attempt = generation
        let body = try JSONSerialization.data(withJSONObject: ["provider": provider.rawValue, "id_token": idToken])
        let data = try await send("/auth/v1/token?grant_type=id_token", method: "POST", body: body, useSession: false)
        let candidate = try parseSession(data)
        guard generation == attempt else { throw BackendError.notSignedIn }
        if let expectedUserID, candidate.userID != expectedUserID { throw BackendError.accountMismatch }
        if provider == .apple {
            guard let appleCode, !appleCode.isEmpty else { throw BackendError.appleReauthorization }
            let linkBody = try JSONSerialization.data(withJSONObject: ["authorization_code": appleCode])
            let linked = try await send("/functions/v1/apple-link", method: "POST", body: linkBody,
                                        useSession: false, explicitBearer: candidate.accessToken)
            try requireSuccess(linked)
        }
        try Task.checkCancellation()
        guard generation == attempt else { throw BackendError.notSignedIn }
        invalidateGeneration()
        store(candidate)
        return candidate
    }

    var pushRegistration: (user: UUID, generation: UInt64)? {
        session.map { ($0.userID, generation) }
    }

    func registerPushToken(_ token: String, environment: String?, installation: UUID, user: UUID,
                           generation expectedGeneration: UInt64) async {
        guard generation == expectedGeneration, session?.userID == user, let environment else { return }
        do {
            try await rpcVoid("register_device_token", [
                "p_token": token, "p_environment": environment,
                "p_installation": installation.uuidString.lowercased(),
            ])
        } catch {
            // Foreground registration retries while the session is still current.
        }
    }

    func signOut(installation: UUID) async {
        let previous = session
        clearSession()
        guard let previous else { return }
        var bearer = previous.accessToken
        if previous.expiresAt <= .now,
           let body = try? JSONSerialization.data(withJSONObject: ["refresh_token": previous.refreshToken]),
           let data = try? await send("/auth/v1/token?grant_type=refresh_token", method: "POST",
                                      body: body, useSession: false),
           let cleanupSession = try? parseSession(data), cleanupSession.userID == previous.userID {
            // Use the refreshed bearer only for cleanup of the signed-out session.
            bearer = cleanupSession.accessToken
        }
        if let body = try? JSONSerialization.data(withJSONObject: ["p_installation": installation.uuidString.lowercased()]) {
            _ = try? await send("/rest/v1/rpc/unregister_device_token", method: "POST",
                                body: body, useSession: false, explicitBearer: bearer)
        }
        _ = try? await send("/auth/v1/logout?scope=local", method: "POST", useSession: false, explicitBearer: bearer)
    }

    func clearSession() {
        invalidateGeneration()
        session = nil
        SecureStore.delete(Self.sessionKey)
    }

    private func invalidateGeneration() {
        generation &+= 1
        refreshTask?.cancel()
        refreshTask = nil
    }

    private func requireSuccess(_ data: Data) throws {
        struct Result: Decodable { let ok: Bool }
        guard (try? JSONDecoder().decode(Result.self, from: data).ok) == true else {
            throw BackendError.server("The server did not confirm the request.")
        }
    }

    func deleteAccount(userID: UUID) async throws {
        let target = userID.uuidString.lowercased()
        let key = "deletion.receipt." + target
        let saved = SecureStore.get(key).flatMap { String(data: $0, encoding: .utf8) }
        let receipt = saved ?? UUID().uuidString.lowercased()
        let attempt = generation
        let endpoint = "/functions/v1/delete-account"
        var payload: [String: Any] = ["user_id": target, "receipt_id": receipt]

        if session?.userID == userID {
            SecureStore.set(Data(receipt.utf8), for: key)
            let body = try JSONSerialization.data(withJSONObject: payload)
            do {
                try requireSuccess(try await send(endpoint, method: "POST", body: body))
                clearSession()
                return
            } catch BackendError.notSignedIn {
                // The response to a previous successful delete may have been lost.
            }
        } else if saved == nil {
            throw BackendError.reauthenticate
        }

        payload["status_only"] = true
        let body = try JSONSerialization.data(withJSONObject: payload)
        do {
            try requireSuccess(try await send(endpoint, method: "POST", body: body, useSession: false))
        } catch BackendError.server("deletion_unconfirmed") {
            throw BackendError.reauthenticate
        }
        guard session == nil || (generation == attempt && session?.userID == userID) else {
            throw BackendError.accountMismatch
        }
        clearSession()
    }

    private func store(_ s: SupabaseSession) {
        session = s
        if let data = try? JSONEncoder().encode(s) { SecureStore.set(data, for: Self.sessionKey) }
    }

    private func parseSession(_ data: Data) throws -> SupabaseSession {
        struct Response: Decodable {
            struct User: Decodable { let id: UUID }
            let access_token: String
            let refresh_token: String
            let expires_in: Double
            let user: User
        }
        let r = try JSONDecoder().decode(Response.self, from: data)
        return SupabaseSession(accessToken: r.access_token, refreshToken: r.refresh_token,
                               expiresAt: Date().addingTimeInterval(r.expires_in), userID: r.user.id)
    }

    private func accessToken() async throws -> String {
        guard let current = session else { throw BackendError.notSignedIn }
        if current.expiresAt.timeIntervalSinceNow >= 60 { return current.accessToken }
        let attempt = generation
        let task: Task<SupabaseSession, Error>
        if let refreshTask {
            task = refreshTask
        } else {
            task = Task {
                defer { if generation == attempt { refreshTask = nil } }
                let body = try JSONSerialization.data(withJSONObject: ["refresh_token": current.refreshToken])
                do {
                    let data = try await send("/auth/v1/token?grant_type=refresh_token", method: "POST",
                                              body: body, useSession: false)
                    let refreshed = try parseSession(data)
                    guard generation == attempt, refreshed.userID == current.userID else {
                        throw BackendError.notSignedIn
                    }
                    store(refreshed)
                    return refreshed
                } catch BackendError.server {
                    if generation == attempt { clearSession() }
                    throw BackendError.notSignedIn
                }
            }
            refreshTask = task
        }
        let refreshed = try await task.value
        guard generation == attempt else { throw BackendError.notSignedIn }
        return refreshed.accessToken
    }

    // MARK: Calls

    func rpc<T: Decodable>(_ name: String, _ params: [String: Any] = [:]) async throws -> T {
        let body = try JSONSerialization.data(withJSONObject: params)
        let data = try await send("/rest/v1/rpc/\(name)", method: "POST", body: body)
        return try JSONDecoder.supabase.decode(T.self, from: data)
    }

    func rpcVoid(_ name: String, _ params: [String: Any] = [:]) async throws {
        let body = try JSONSerialization.data(withJSONObject: params)
        _ = try await send("/rest/v1/rpc/\(name)", method: "POST", body: body)
    }

    func get<T: Decodable>(_ path: String) async throws -> T {
        let data = try await send(path)
        return try JSONDecoder.supabase.decode(T.self, from: data)
    }

    @discardableResult
    func invoke(_ function: String, _ body: [String: Any] = [:]) async throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: body)
        return try await send("/functions/v1/\(function)", method: "POST", body: data)
    }

    // MARK: Transport

    private func send(_ path: String, method: String = "GET", body: Data? = nil,
                      useSession: Bool = true, explicitBearer: String? = nil) async throws -> Data {
        let requestGeneration = generation
        if useSession, let expected = Self.expectedUserID, session?.userID != expected {
            throw BackendError.notSignedIn
        }
        guard BackendConfig.isConfigured else { throw BackendError.notConfigured }
        guard let url = URL(string: BackendConfig.supabaseURL.absoluteString + path) else {
            throw BackendError.network("Bad URL")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.httpBody = body
        req.timeoutInterval = 20
        req.setValue(BackendConfig.anonKey, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let bearer = useSession ? try await accessToken() : (explicitBearer ?? BackendConfig.anonKey)
        guard !useSession || generation == requestGeneration else { throw BackendError.notSignedIn }
        req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")

        let (data, response): (Data, URLResponse)
        do { (data, response) = try await URLSession.shared.data(for: req) }
        catch { throw BackendError.network(error.localizedDescription) }

        guard !useSession || generation == requestGeneration else { throw BackendError.notSignedIn }
        guard let http = response as? HTTPURLResponse else { throw BackendError.network("No response") }
        guard (200..<300).contains(http.statusCode) else {
            let message = Self.errorMessage(data, status: http.statusCode)
            if useSession && http.statusCode == 401 { throw BackendError.notSignedIn }
            if message == "apple_reauthorization_required" { throw BackendError.appleReauthorization }
            throw BackendError.server(message)
        }
        return data
    }

    private static func errorMessage(_ data: Data, status: Int) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["message", "msg", "error_description", "error"] {
                if let s = obj[key] as? String, !s.isEmpty { return s }
            }
        }
        return "Request failed (\(status))."
    }
}
