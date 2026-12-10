import SaunaKit
import UIKit
import WidgetKit

/// Push glue: APNs registration, the device and ActivityKit tokens, and the bridge's silent
/// pushes, which refresh the widget snapshot.
final class AppDelegate: NSObject, UIApplicationDelegate {
    private let activityTokens = ActivityTokenObserver()
    private var tokenSync: PushTokenSync?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Also on background launches (push-to-start, silent push): the tokens must keep flowing.
        connect(requestingAuthorization: application.applicationState != .background)
        NotificationCenter.default.addObserver(
            self, selector: #selector(willEnterForeground),
            name: UIApplication.willEnterForegroundNotification, object: nil)
        return true
    }

    /// Back from the background: hand the APNs token to the bridge again (it may have dropped it,
    /// say after Apple rejected an old token). iOS answers the registration with the same token
    /// through `didRegisterForRemoteNotificationsWithDeviceToken`.
    @objc private func willEnterForeground() {
        guard let sync = tokenSync else { return }
        Task { @MainActor in
            await sync.enteredForeground()
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    /// The paired device changed (pairing, re-pairing, unpairing).
    func pairingChanged() {
        connect(requestingAuthorization: true)
    }

    /// A fresh token sync per paired device, so a new device gets every token again.
    private func connect(requestingAuthorization: Bool) {
        activityTokens.stop()
        guard let client = BridgeSession.pairedClient() else {
            tokenSync = nil
            return
        }
        let sync = PushTokenSync(api: client)
        tokenSync = sync
        activityTokens.start(sync)
        PushRegistrar.register(requestingAuthorization: requestingAuthorization)
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        guard let sync = tokenSync else { return }
        Task { await sync.apnsToken(deviceToken) }
    }

    /// Silent push (`content-available`): the status changed, refresh the widgets.
    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        let aps = userInfo["aps"] as? [String: Any]
        guard (aps?["content-available"] as? Int) == 1 else { return .noData }
        guard let client = BridgeSession.pairedClient() else { return .noData }
        do {
            let status = try await client.status()
            AppGroupSnapshotStore().save(status, at: .now)
            WidgetCenter.shared.reloadAllTimelines()
            return .newData
        } catch {
            return .failed
        }
    }
}
