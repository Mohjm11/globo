//  Push.swift
//  Nudge notifications: ask permission when the user starts co-parenting, register the device token
//  with the backend. Needs the Push Notifications capability + backend/nudge deployed.
//  Target membership: App only.

import UIKit
import UserNotifications

final class PushDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { try? await SupabaseClient.shared.rpcVoid("register_device_token", ["p_token": hex]) }
    }
}

enum PushRegistrar {
    /// Call when the user starts co-parenting (the only moment a nudge matters).
    @MainActor
    static func requestAndRegister() async {
        let granted = (try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound])) ?? false
        if granted { UIApplication.shared.registerForRemoteNotifications() }
    }

    /// Call on launch when signed in: re-registers so the token stays fresh (no prompt).
    @MainActor
    static func registerIfAuthorized() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if settings.authorizationStatus == .authorized { UIApplication.shared.registerForRemoteNotifications() }
    }
}
