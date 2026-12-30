#if canImport(UIKit)
import UIKit
import UserNotifications

@MainActor
public enum BunloopPushPermission {
    public static func status() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    public static func request() async throws -> UNAuthorizationStatus {
        _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        return await status()
    }

    /// Call again on launch or resume to get the current APNs token through your app delegate.
    public static func registerWithAPNs() {
        UIApplication.shared.registerForRemoteNotifications()
    }

    public static func canReceive(_ status: UNAuthorizationStatus) -> Bool {
        switch status {
        case .authorized, .provisional, .ephemeral: true
        default: false
        }
    }
}
#endif
