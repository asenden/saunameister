import UIKit
import UserNotifications

/// Registers with APNs (the device token arrives in `AppDelegate`) and asks for permission to
/// show the bridge's alerts. Silent pushes and Live Activity pushes need no permission.
@MainActor
enum PushRegistrar {
    static func register(requestingAuthorization: Bool) {
        UIApplication.shared.registerForRemoteNotifications()
        guard requestingAuthorization else { return }
        Task {
            // The system asks only once; a refusal just means no alerts.
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        }
    }
}
