//  BackendConfig.swift
//  Supabase project settings. The anon key is PUBLIC by design (row-level security protects data).
//  Target membership: App only.

import Foundation

enum BackendConfig {
    /// TODO: paste your project URL, e.g. https://abcd1234.supabase.co
    static let supabaseURL = URL(string: "https://YOUR-PROJECT.supabase.co")!
    /// TODO: paste your project's anon (public) key.
    static let anonKey = "YOUR-ANON-KEY"

    /// False until you fill in the two values above. Everything cloud-related degrades gracefully.
    static var isConfigured: Bool {
        !supabaseURL.absoluteString.contains("YOUR-PROJECT") && anonKey != "YOUR-ANON-KEY"
    }
}
