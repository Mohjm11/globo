import UIKit
import UserNotifications

enum DeviceInstallation {
    static let id: UUID = {
        let key = "blobo.installation"
        if let saved = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: saved) {
            return id
        }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString.lowercased(), forKey: key)
        return id
    }()
}

@MainActor
final class PushDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        PushRegistrar.receivedToken(hex)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PushRegistrar.registrationFailed()
    }
}

@MainActor
enum PushRegistrar {
    private struct Registration: Equatable {
        let user: UUID
        let generation: UInt64
    }

    private static var pending: Registration?
    private static var queued: Registration?
    private static var callbackTimeout: Task<Void, Never>?

    static func requestAndRegister() async {
        guard let registration = await currentRegistration() else { return }
        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        if granted, await currentRegistration() == registration { register(registration) }
    }

    static func registerIfAuthorized() async {
        guard let registration = await currentRegistration() else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if settings.authorizationStatus == .authorized, await currentRegistration() == registration {
            register(registration)
        }
    }

    private static func currentRegistration() async -> Registration? {
        await SupabaseClient.shared.pushRegistration.map { Registration(user: $0.user, generation: $0.generation) }
    }

    private static func register(_ registration: Registration) {
        guard pending == nil else {
            if pending != registration { queued = registration }
            return
        }
        pending = registration
        callbackTimeout = Task {
            do {
                try await Task.sleep(for: .seconds(20))
                if pending == registration { finishRegistration() }
            } catch {}
        }
        UIApplication.shared.registerForRemoteNotifications()
    }

    static func receivedToken(_ token: String) {
        let registration = pending
        finishRegistration()
        guard let registration else { return }
        let environment = Bundle.main.object(forInfoDictionaryKey: "BloboAPNSEnvironment") as? String
        Task {
            await SupabaseClient.shared.registerPushToken(token, environment: environment,
                                                         installation: DeviceInstallation.id, user: registration.user,
                                                         generation: registration.generation)
        }
    }

    static func registrationFailed() { finishRegistration() }

    private static func finishRegistration() {
        pending = nil
        callbackTimeout?.cancel()
        callbackTimeout = nil
        guard let next = queued else { return }
        queued = nil
        Task {
            if await currentRegistration() == next { register(next) }
        }
    }

    static func stopLocalDelivery() {
        queued = nil
        UIApplication.shared.unregisterForRemoteNotifications()
    }
}
