import ActivityKit
import SaunaKit

/// Hands the ActivityKit tokens to `PushTokenSync`: the push-to-start token (the bridge starts the
/// Live Activity with it) and each activity's push token (the bridge updates and ends it with it).
@MainActor
final class ActivityTokenObserver {
    private var tasks: [Task<Void, Never>] = []
    private var observed: Set<String> = []

    /// Starts observing for `sync`, replacing any earlier observation.
    func start(_ sync: PushTokenSync) {
        stop()
        tasks.append(Task {
            for await token in Activity<SaunaActivityAttributes>.pushToStartTokenUpdates {
                await sync.pushToStartToken(token)
            }
        })
        tasks.append(Task { [weak self] in
            // Activities still running from before this launch, then every new one.
            for activity in Activity<SaunaActivityAttributes>.activities {
                self?.observe(activity, sync)
            }
            for await activity in Activity<SaunaActivityAttributes>.activityUpdates {
                self?.observe(activity, sync)
            }
        })
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        observed = []
    }

    /// The bridge keeps one activity token per device. An ended activity stays listed until it is
    /// dismissed (up to 5 min); its token must never replace the running activity's token.
    private func observe(_ activity: Activity<SaunaActivityAttributes>, _ sync: PushTokenSync) {
        guard Self.isRunning(activity), observed.insert(activity.id).inserted else { return }
        tasks.append(Task {
            for await token in activity.pushTokenUpdates {
                guard Self.isRunning(activity) else { break }
                await sync.activityToken(token)
            }
        })
    }

    private static func isRunning(_ activity: Activity<SaunaActivityAttributes>) -> Bool {
        [.active, .stale].contains(activity.activityState)
    }
}
