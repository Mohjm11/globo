//  BackendConfig.swift
//  Supabase project settings. The publishable key is public by design (row-level security protects data).
//  Target membership: App only.

import Foundation

enum BackendConfig {
    static let supabaseURL = URL(string: "https://kzubbauytedmokqzfijg.supabase.co")!
    static let anonKey = "sb_publishable_GX_qTgyDfkrnkoJLIsbaKg_8MFYISvX"

    /// False until you fill in the two values above. Everything cloud-related degrades gracefully.
    static var isConfigured: Bool {
        !supabaseURL.absoluteString.contains("YOUR-PROJECT") && anonKey != "YOUR-ANON-KEY"
    }
}
