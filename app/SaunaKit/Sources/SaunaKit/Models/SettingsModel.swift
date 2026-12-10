import Foundation
import Observation

/// Logic of the "Mehr" tab: devices, notification kinds, pairing codes, passkey registration.
@MainActor @Observable
public final class SettingsModel {
    public private(set) var devices: [DeviceDTO] = []
    /// Notification kinds on/off. The bridge has no GET for them, so the last saved values are kept locally.
    public private(set) var prefs: [String: Bool]
    public private(set) var error: String?
    public private(set) var isLoading = false
    public private(set) var needsPairing = false

    public static let prefTitles: [(key: String, title: String)] = [
        ("session_started", "Saunagang gestartet"),
        ("ready", "Sauna ist bereit"),
        ("session_ended", "Saunagang beendet"),
        ("start_failed", "Start nicht angekommen"),
        ("not_rising", "Temperatur steigt nicht"),
        ("module_offline", "WLAN-Modul offline"),
        ("sauna_offline", "Sauna 15 min offline"),
        ("klafs_login_failed", "Klafs-Anmeldung fehlgeschlagen"),
    ]

    static let defaultsKey = "notificationPrefs"

    /// Where the notification toggles are kept: the App Group defaults.
    public static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: SaunaConfig.appGroup) ?? .standard
    }

    /// A new pairing gives a new bridge device row with every kind on: forget the old row's toggles.
    public static func clearSavedPrefs(in defaults: UserDefaults = sharedDefaults) {
        defaults.removeObject(forKey: defaultsKey)
    }

    @ObservationIgnored private let api: any BridgeAPI
    @ObservationIgnored private let credentials: any CredentialStore
    @ObservationIgnored private let defaults: UserDefaults

    public init(
        api: any BridgeAPI,
        credentials: any CredentialStore,
        defaults: UserDefaults = SettingsModel.sharedDefaults
    ) {
        self.api = api
        self.credentials = credentials
        self.defaults = defaults
        let saved = defaults.dictionary(forKey: Self.defaultsKey) as? [String: Bool] ?? [:]
        prefs = Dictionary(uniqueKeysWithValues: Self.prefTitles.map { ($0.key, saved[$0.key] ?? true) })
    }

    public func loadDevices() async {
        await run { self.devices = try await $0.devices() }
    }

    /// Sends only the changed key (the bridge merges it into the stored prefs); rolls back on failure.
    public func setPref(_ key: String, _ value: Bool) async {
        let previous = prefs[key]
        prefs[key] = value
        do {
            try await api.updatePush(apnsToken: nil, pushToStartToken: nil, activityToken: nil, prefs: [key: value])
            defaults.set(prefs, forKey: Self.defaultsKey)
            error = nil
        } catch {
            prefs[key] = previous
            handle(error)
        }
    }

    /// Revoking this device unpairs it.
    public func revoke(_ device: DeviceDTO) async {
        do {
            try await api.revokeDevice(id: device.id)
        } catch {
            handle(error)
            return
        }
        if device.isMe {
            credentials.clear()
            needsPairing = true
        } else {
            await loadDevices()
        }
    }

    public func newPairingCode() async -> PairingCode? {
        var code: PairingCode?
        await run { code = try await $0.pairingCode() }
        return code
    }

    /// PIN-confirmed registration of this device's passkey. The PIN is only passed on, never stored.
    /// The registration challenge is the one inside the WebAuthn options, not the PIN challenge.
    public func registerPasskey(pin: String, userName: String, passkeys: any PasskeyAuthorizing) async -> Bool {
        isLoading = true
        defer { isLoading = false }
        do {
            let challenge = try await api.passkeyChallenge()
            let json = try await api.passkeyOptions(challengeID: challenge.challengeID, pin: pin, userName: userName)
            let options = try RegistrationOptions.parse(json)
            guard options.rpID == SaunaConfig.relyingParty else { throw PasskeyError.unavailable }
            let credential = try await passkeys.register(options)
            _ = try await api.registerPasskey(challengeID: options.challengeID, credentialJSON: credential)
            error = nil
            return true
        } catch PasskeyError.cancelled {
            return false
        } catch PasskeyError.unavailable {
            error = "Passkey nicht verfügbar"
            return false
        } catch is DecodingError {
            error = "Unerwartete Antwort vom Dienst"
            return false
        } catch {
            handle(error)
            return false
        }
    }

    private func run(_ work: (any BridgeAPI) async throws -> Void) async {
        isLoading = true
        defer { isLoading = false }
        do {
            try await work(api)
            error = nil
        } catch {
            handle(error)
        }
    }

    private func handle(_ failure: any Error) {
        switch ClientFailure(failure) {
        case .unauthorized:
            credentials.clear()
            needsPairing = true
        case .message(let text): error = text
        case .ignored: break
        }
    }
}
