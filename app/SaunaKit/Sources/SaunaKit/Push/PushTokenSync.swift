import Foundation

/// Uploads the APNs device token and the two ActivityKit tokens to `PUT /devices/me/push`.
///
/// Each token goes out alone, as lowercase hex. Sends of one kind run one after another, in call
/// order, so the bridge (one slot per kind) always ends with the newest token. A token replaced by
/// a newer one before its turn is not sent at all. A token equal to the last one the bridge
/// *accepted* for its kind is not sent again; a failed send (including `.unauthorized`, which the
/// screens handle by returning to pairing) is not remembered, so the next delivery retries.
/// `enteredForeground()` lifts that for the APNs token, so each return to the app hands it over again.
/// One instance per paired device: a new pairing starts with a new instance.
public actor PushTokenSync {
    private enum Kind: Hashable {
        case apns, pushToStart, activity
    }

    private let api: any BridgeAPI
    /// Newest token handed in per kind (sent, in flight or waiting).
    private var newest: [Kind: String] = [:]
    /// Last token the bridge accepted per kind.
    private var accepted: [Kind: String] = [:]
    /// Last queued send per kind; the next one waits for it.
    private var queue: [Kind: Task<Void, Never>] = [:]

    public init(api: any BridgeAPI) {
        self.api = api
    }

    /// The app came back to the foreground: the next APNs token goes out again even if the bridge
    /// accepted it before, since the bridge may have dropped it meanwhile (Apple rejected it, the
    /// store was reset). The ActivityKit tokens keep their dedupe: they change with each activity.
    public func enteredForeground() {
        accepted[.apns] = nil
    }

    public func apnsToken(_ data: Data) async { await upload(.apns, data) }
    public func pushToStartToken(_ data: Data) async { await upload(.pushToStart, data) }
    public func activityToken(_ data: Data) async { await upload(.activity, data) }

    private func upload(_ kind: Kind, _ data: Data) async {
        let hex = data.map { String(format: "%02x", $0) }.joined()
        newest[kind] = hex
        let previous = queue[kind]
        let send = Task {
            await previous?.value
            await self.send(kind, hex)
        }
        queue[kind] = send
        await send.value
    }

    private func send(_ kind: Kind, _ hex: String) async {
        // Replaced while waiting (the newer one follows), or already at the bridge.
        guard newest[kind] == hex, accepted[kind] != hex else { return }
        do {
            try await api.updatePush(
                apnsToken: kind == .apns ? hex : nil,
                pushToStartToken: kind == .pushToStart ? hex : nil,
                activityToken: kind == .activity ? hex : nil,
                prefs: nil)
            accepted[kind] = hex
        } catch {
            // Nothing to show: push setup is silent. Not marking it as sent is the retry.
        }
    }
}
