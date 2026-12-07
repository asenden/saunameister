import Foundation

/// "Neu koppeln" gives this phone a new device row on the bridge. The old row would keep its APNs and
/// push-to-start tokens (duplicate alerts, a second Live Activity per start), so it is revoked.
public enum Repairing {
    /// The old row this pairing replaces: same bridge, different id. An id from another host means
    /// nothing on this bridge and is never revoked here.
    public static func replacedDeviceID(old: Credentials?, new: Credentials) -> Int? {
        guard let old, old.host.lowercased() == new.host.lowercased(), old.deviceID != new.deviceID else { return nil }
        return old.deviceID
    }

    /// Best effort with the NEW device's client: failures are ignored (the row may already be gone).
    public static func revokeReplaced(old: Credentials?, new: Credentials, api: any BridgeAPI) async {
        guard let id = replacedDeviceID(old: old, new: new) else { return }
        try? await api.revokeDevice(id: id)
    }
}
