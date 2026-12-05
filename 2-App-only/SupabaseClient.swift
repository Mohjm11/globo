//  SupabaseClient.swift
//  Tiny REST client for Supabase (no SDK, no dependencies): token exchange, PostgREST RPC/select,
//  edge functions. Session lives in the Keychain and refreshes automatically.
//  Target membership: App only.

import Foundation
import Security

enum BackendError: Error, LocalizedError, Equatable {
    case notConfigured, notSignedIn
    case server(String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: "The cloud service isn't set up in this build yet."
        case .notSignedIn: "Please sign in first."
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
    private static let sessionKey = "supabase.session"
    private var session: SupabaseSession?

    init() {
        if let data = SecureStore.get(Self.sessionKey) {
            session = try? JSONDecoder().decode(SupabaseSession.self, from: data)
        }
    }

    var isSignedIn: Bool { session != nil }
    var userID: UUID? { session?.userID }

    // MARK: Auth

    /// Exchanges a Sign in with Apple / Google ID token for a Supabase session.
    func signIn(provider: AuthProvider, idToken: String) async throws -> SupabaseSession {
        let body = try JSONSerialization.data(withJSONObject: ["provider": provider.rawValue, "id_token": idToken])
        let data = try await send("/auth/v1/token?grant_type=id_token", method: "POST", body: body, useSession: false)
        let s = try parseSession(data)
        store(s)
        return s
    }

    func signOut() async {
        if session != nil { _ = try? await send("/auth/v1/logout", method: "POST") }
        clearSession()
    }

    func clearSession() {
        session = nil
        SecureStore.delete(Self.sessionKey)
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
        guard var s = session else { throw BackendError.notSignedIn }
        if s.expiresAt.timeIntervalSinceNow < 60 {
            do {
                let body = try JSONSerialization.data(withJSONObject: ["refresh_token": s.refreshToken])
                let data = try await send("/auth/v1/token?grant_type=refresh_token", method: "POST",
                                          body: body, useSession: false)
                s = try parseSession(data)
                store(s)
            } catch BackendError.server {
                clearSession()
                throw BackendError.notSignedIn
            }
        }
        return s.accessToken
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
                      useSession: Bool = true) async throws -> Data {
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
        let bearer = useSession ? try await accessToken() : BackendConfig.anonKey
        req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")

        let (data, response): (Data, URLResponse)
        do { (data, response) = try await URLSession.shared.data(for: req) }
        catch { throw BackendError.network(error.localizedDescription) }

        guard let http = response as? HTTPURLResponse else { throw BackendError.network("No response") }
        guard (200..<300).contains(http.statusCode) else {
            throw BackendError.server(Self.errorMessage(data, status: http.statusCode))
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
