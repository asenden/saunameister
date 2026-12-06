import Foundation
import Observation
import SaunaKit

enum AppTab: Hashable {
    case sauna, history, programs, more
}

/// A request to show the start sheet. `scheduled` opens it with "Start um …" chosen;
/// `autoStart` begins the Face ID start right away (the user already tapped "Starten").
struct StartRequest: Identifiable, Equatable {
    let id = UUID()
    var scheduled = false
    var autoStart = false
}

/// Calls `POST /pair` (no token yet): base URL, code, device name, person → device id and token.
typealias PairFunction = @Sendable (URL, String, String, String) async throws -> (deviceID: Int, token: String)

/// Credentials for a host other than the pinned bridge.
struct PairingRefused: Error {}

/// The models of one paired device. Built after pairing, discarded when the device is unpaired.
@MainActor
final class AppSession {
    let host: String
    let api: any BridgeAPI
    let passkeys: any PasskeyAuthorizing
    let sauna: SaunaModel
    let history: HistoryModel
    let programs: ProgramsModel
    let settings: SettingsModel

    init(
        host: String,
        api: any BridgeAPI,
        credentials: any CredentialStore,
        snapshots: any SnapshotStore,
        passkeys: any PasskeyAuthorizing,
        defaults: UserDefaults? = nil
    ) {
        self.host = host
        self.api = api
        self.passkeys = passkeys
        sauna = SaunaModel(api: api, credentials: credentials, snapshots: snapshots)
        history = HistoryModel(api: api)
        programs = ProgramsModel(api: api)
        settings = defaults.map { SettingsModel(api: api, credentials: credentials, defaults: $0) }
            ?? SettingsModel(api: api, credentials: credentials)
    }

    /// The bridge no longer knows this device's token (any screen may notice first).
    var needsPairing: Bool {
        sauna.needsPairing || history.needsPairing || programs.needsPairing || settings.needsPairing
    }

    /// A fresh coordinator per start sheet: every flow starts from `.idle`.
    func makeStartCoordinator() -> StartCoordinator {
        StartCoordinator(api: api, passkeys: passkeys)
    }
}

/// Composition root: credentials, the paired session, navigation state and deep links.
@MainActor @Observable
final class AppEnvironment {
    private(set) var session: AppSession?
    var selectedTab: AppTab = .sauna
    var startRequest: StartRequest?
    /// Re-pairing while paired; opened only by the user ("Neu koppeln").
    var showsPairingSheet = false
    /// Values from a `saunabridge://pair?...` link for the pairing form (pre-fill only).
    private(set) var pairingPrefill: PairingLink?

    @ObservationIgnored let credentials: any CredentialStore
    @ObservationIgnored let pair: PairFunction
    @ObservationIgnored private let snapshots: any SnapshotStore
    @ObservationIgnored private let passkeys: any PasskeyAuthorizing
    @ObservationIgnored private let makeAPI: @MainActor (Credentials) -> any BridgeAPI
    @ObservationIgnored private let defaults: UserDefaults?

    init(
        credentials: any CredentialStore,
        snapshots: any SnapshotStore,
        passkeys: any PasskeyAuthorizing,
        defaults: UserDefaults? = nil,
        pair: @escaping PairFunction,
        makeAPI: @escaping @MainActor (Credentials) -> any BridgeAPI
    ) {
        self.credentials = credentials
        self.snapshots = snapshots
        self.passkeys = passkeys
        self.defaults = defaults
        self.pair = pair
        self.makeAPI = makeAPI
        // The bridge host is pinned; credentials for any other host count as unpaired.
        if let saved = credentials.load(), saved.host == SaunaConfig.relyingParty {
            session = makeSession(saved)
        }
    }

    static func live() -> AppEnvironment {
        let credentials = KeychainCredentialStore.shared()
        return AppEnvironment(
            credentials: credentials,
            snapshots: AppGroupSnapshotStore(),
            passkeys: PlatformPasskeys(),
            pair: { baseURL, code, deviceName, person in
                try await BridgeClient.pair(baseURL: baseURL, code: code, deviceName: deviceName, person: person)
            },
            makeAPI: { saved in
                BridgeClient(baseURL: apiBase(host: saved.host), token: { credentials.load()?.token })
            }
        )
    }

    /// `https://<host>/api/v1`, like a pairing link's base URL.
    static func apiBase(host: String) -> URL {
        URL(string: "https://\(host)/api/v1") ?? SaunaConfig.apiBase
    }

    // MARK: pairing

    /// Stores the new device token and builds the models for it.
    func completePairing(_ new: Credentials) throws {
        guard new.host == SaunaConfig.relyingParty else { throw PairingRefused() }
        try credentials.save(new)
        pairingPrefill = nil
        showsPairingSheet = false
        selectedTab = .sauna
        session = makeSession(new)
    }

    /// The pairing sheet was closed: a pre-filled code is not kept for later.
    func clearPairingPrefill() {
        pairingPrefill = nil
    }

    /// Back to the pairing screen; polling stops with the discarded session.
    func unpair() {
        credentials.clear()
        startRequest = nil
        showsPairingSheet = false
        session = nil
    }

    // MARK: deep links

    func handle(_ url: URL) {
        if let link = PairingLink.parse(url) {
            // Only pre-fills: while paired, re-pairing still needs the user to tap "Neu koppeln".
            pairingPrefill = link
            return
        }
        guard url.scheme?.lowercased() == "saunabridge", url.host()?.lowercased() == "start" else { return }
        guard session != nil else { return }   // not paired: the pairing screen is already showing
        selectedTab = .sauna
        startRequest = StartRequest()
    }

    private func makeSession(_ saved: Credentials) -> AppSession {
        AppSession(
            host: saved.host, api: makeAPI(saved), credentials: credentials,
            snapshots: snapshots, passkeys: passkeys, defaults: defaults)
    }
}
