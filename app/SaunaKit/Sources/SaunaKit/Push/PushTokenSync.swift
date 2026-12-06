import Foundation

/// Uploads the APNs device token and the two ActivityKit tokens to `PUT /devices/me/push`.
///
/// Each token goes out alone, as lowercase hex. A token equal to the last one the bridge
/// *accepted* for its kind is not sent again; a failed send (including `.unauthorized`, which
/// the screens handle by returning to pairing) is not remembered, so the next delivery retries.
/// One instance per paired device: a new pairing starts with a new instance.
public actor PushTokenSync {
    private enum Kind: Hashable {
        case apns, pushToStart, activity
    }

    private let api: any BridgeAPI
    private var accepted: [Kind: String] = [:]

    public init(api: any BridgeAPI) {
        self.api = api
    }

    public func apnsToken(_ data: Data) async { await upload(.apns, data) }
    public func pushToStartToken(_ data: Data) async { await upload(.pushToStart, data) }
    public func activityToken(_ data: Data) async { await upload(.activity, data) }

    private func upload(_ kind: Kind, _ data: Data) async {
        let hex = data.map { String(format: "%02x", $0) }.joined()
        guard accepted[kind] != hex else { return }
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
