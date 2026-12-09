import Foundation
import SaunaKit

/// Data for SwiftUI previews: the SaunaKit test fixtures as JSON strings (the package's test
/// resources are not part of the app) and a `BridgeAPI` fake that never touches the network.
enum PreviewData {
    enum Scenario {
        case off, heating, ready, offline, stale, bridgeError, cabinCheck
    }

    // MARK: statuses

    /// A fixture status with its times moved next to "now" so the texts look live.
    static func status(_ scenario: Scenario, now: Date = .now) -> StatusDTO {
        var s = decode(StatusDTO.self, statusHeatingJSON)
        s.updatedAt = now
        s.forecastReadyAt = now.addingTimeInterval(24 * 60)
        s.session?.startedAt = now.addingTimeInterval(-20 * 60)
        switch scenario {
        case .off:
            s = decode(StatusDTO.self, statusOffJSON)
            s.updatedAt = now
        case .heating:
            break
        case .ready:
            s.mode = .sanarium
            s.state = .ready
            s.currentTemperature = 60
            s.currentHumidity = 42
            s.targetTemperature = 60
            s.humLevel = 6
            s.remainingMinutes = 95
            s.forecastReadyAt = nil
            s.light = LightState(on: true, brightness: 7)
            s.session?.readyAt = now.addingTimeInterval(-12 * 60)
        case .offline:
            // as seen live: an offline Sanarium still reporting its last temperature
            s.mode = .sanarium
            s.state = .offline
            s.connected = false
            s.currentTemperature = 47
            s.targetTemperature = 55
            s.humLevel = 3
            s.forecastReadyAt = nil
            s.session = nil
        case .stale:
            s.updatedAt = now.addingTimeInterval(-15 * 60)
        case .bridgeError:
            s.bridgeStatus = "klafs_login_failed"
        case .cabinCheck:
            s = decode(StatusDTO.self, statusOffJSON)
            s.updatedAt = now
            s.cabinCheckRequired = true
        }
        return s
    }

    static var programs: [Program] { decode([Program].self, programsJSON) }
    static var sessions: [SessionSummary] { decode([SessionSummary].self, sessionsJSON) }
    static var sessionDetail: SessionDetail { decode(SessionDetail.self, sessionDetailJSON) }
    static var sanariumDetail: SessionDetail { decode(SessionDetail.self, sanariumDetailJSON) }
    static var devices: [DeviceDTO] { decode([DeviceDTO].self, devicesJSON) }
    static var pairingCode: PairingCode {
        PairingCode(
            code: "K7QF-2M9X", expiresAt: .now.addingTimeInterval(10 * 60),
            qrPayload: "saunabridge://pair?host=sauna.jb23.myds.me&code=K7QF-2M9X")
    }

    // MARK: models

    static let credentials = Credentials(deviceID: 1, token: "preview", host: SaunaConfig.relyingParty)
    static var defaults: UserDefaults { UserDefaults(suiteName: "preview.sauna") ?? .standard }

    /// Models whose bridge answers with the scenario's status (`.stale` cannot reach it).
    @MainActor
    static func session(_ scenario: Scenario) -> AppSession {
        let status = status(scenario)
        return AppSession(
            host: SaunaConfig.relyingParty,
            api: PreviewBridge(status: status, reachable: scenario != .stale),
            credentials: InMemoryCredentialStore(credentials),
            snapshots: InMemorySnapshotStore(Snapshot(status: status, savedAt: .now)),
            passkeys: PreviewPasskeys(),
            defaults: defaults)
    }

    @MainActor
    static func environment(paired: Bool, scenario: Scenario = .heating) -> AppEnvironment {
        let status = status(scenario)
        return AppEnvironment(
            credentials: InMemoryCredentialStore(paired ? credentials : nil),
            snapshots: InMemorySnapshotStore(Snapshot(status: status, savedAt: .now)),
            passkeys: PreviewPasskeys(),
            defaults: defaults,
            pair: { _, _, _, _ in (deviceID: 2, token: "preview") },
            makeAPI: { _ in PreviewBridge(status: status, reachable: true) })
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ json: String) -> T {
        do {
            return try JSONDecoder.bridge.decode(type, from: Data(json.utf8))
        } catch {
            fatalError("Preview fixture does not decode: \(error)")
        }
    }

    // MARK: fixtures (from SaunaKit/Tests/SaunaKitTests/Fixtures)

    static let statusHeatingJSON = """
    {"mode": "sauna", "state": "heating", "connected": true,
     "current_temperature": 62, "current_humidity": null, "target_temperature": 80,
     "targets": {"sauna": 80, "sanarium": 60, "infrared": 45},
     "hum_level": 0, "ir_level": 0, "scheduled_start": null,
     "bathing_time": {"set": false, "hours": 2, "minutes": 15}, "remaining_minutes": null,
     "light": {"on": false, "brightness": 10}, "sunset": {"on": false, "brightness": 3},
     "session": {"id": 12, "started_at": "2026-12-06T17:50:00+01:00", "ready_at": null},
     "forecast_ready_at": "2026-12-06T18:42:00+01:00",
     "updated_at": "2026-12-06T17:56:10+01:00", "bridge_status": "ok"}
    """

    static let statusOffJSON = """
    {"mode":"infrared","state":"off","connected":true,"current_temperature":null,"current_humidity":null,
     "target_temperature":45,"targets":{"sauna":60,"sanarium":60,"infrared":45},"hum_level":0,"ir_level":10,
     "scheduled_start":null,"bathing_time":{"set":false,"hours":0,"minutes":30},"remaining_minutes":null,
     "light":{"on":false,"brightness":10},"sunset":{"on":true,"brightness":10},"session":null,
     "forecast_ready_at":null,"updated_at":"2026-12-06T23:08:23+01:00","bridge_status":"ok"}
    """

    static let programsJSON = """
    [{"id": "1a3d7528-5a50-4a18-ac68-75701052aa96", "name": "Finnische Sauna", "mode": "sauna", "temperature": 90, "hum_level": 0, "ir_level": 0, "is_default": true},
     {"id": "1a3d7528-5b50-4a18-ac68-75701052aa97", "name": "Classic", "mode": "sauna", "temperature": 80, "hum_level": 0, "ir_level": 0, "is_default": false},
     {"id": "1a3d7528-5c50-4a18-ac68-75701052aa98", "name": "Kurzbesuch", "mode": "sauna", "temperature": 70, "hum_level": 0, "ir_level": 0, "is_default": false},
     {"id": "1a3d7528-6250-4a18-ac68-75701052aa9e", "name": "Sanarium Standard", "mode": "sanarium", "temperature": 55, "hum_level": 5, "ir_level": 0, "is_default": true},
     {"id": "1a3d7528-6350-4a18-ac68-75701052aa9f", "name": "Mild", "mode": "sanarium", "temperature": 45, "hum_level": 7, "ir_level": 0, "is_default": false},
     {"id": "1a3d7528-6450-4a18-ac68-75701052aaa0", "name": "Kräuter", "mode": "sanarium", "temperature": 50, "hum_level": 6, "ir_level": 0, "is_default": false},
     {"id": "1a3d7528-6a50-4a18-ac68-75701052aaa6", "name": "Infrarot Standard", "mode": "infrared", "temperature": 45, "hum_level": 0, "ir_level": 5, "is_default": true},
     {"id": "1a3d7528-6b50-4a18-ac68-75701052aaa7", "name": "Tiefenwärme", "mode": "infrared", "temperature": 55, "hum_level": 0, "ir_level": 8, "is_default": false}]
    """

    static let sessionsJSON = """
    [{"id": 12, "started_at": "2026-12-06T17:50:00+01:00", "ended_at": "2026-12-06T19:20:00+01:00",
      "mode": "sauna", "target": 80, "ready_at": "2026-12-06T18:38:00+01:00", "heatup_minutes": 48, "max_temperature": 82},
     {"id": 11, "started_at": "2026-12-04T19:05:00+01:00", "ended_at": "2026-12-04T20:30:00+01:00",
      "mode": "sanarium", "target": 60, "ready_at": "2026-12-04T19:40:00+01:00", "heatup_minutes": 35, "max_temperature": 61},
     {"id": 10, "started_at": "2026-12-01T18:00:00+01:00", "ended_at": "2026-12-01T18:20:00+01:00",
      "mode": "infrared", "target": 45, "ready_at": null, "heatup_minutes": null, "max_temperature": 38}]
    """

    static let sessionDetailJSON = """
    {"id": 12, "started_at": "2026-12-06T17:50:00+01:00", "ended_at": "2026-12-06T19:20:00+01:00",
     "mode": "sauna", "target": 80, "ready_at": "2026-12-06T18:38:00+01:00", "heatup_minutes": 48, "max_temperature": 82,
     "points": [
      {"at": "2026-12-06T17:50:00+01:00", "temperature": 21, "target": 80, "humidity": null},
      {"at": "2026-12-06T18:10:00+01:00", "temperature": 52, "target": 80, "humidity": null},
      {"at": "2026-12-06T18:38:00+01:00", "temperature": 80, "target": 80, "humidity": 12},
      {"at": "2026-12-06T19:00:00+01:00", "temperature": 82, "target": 80, "humidity": 10}
     ]}
    """

    static let sanariumDetailJSON = """
    {"id": 11, "started_at": "2026-12-04T19:05:00+01:00", "ended_at": "2026-12-04T20:30:00+01:00",
     "mode": "sanarium", "target": 60, "ready_at": "2026-12-04T19:40:00+01:00", "heatup_minutes": 35, "max_temperature": 61,
     "points": [
      {"at": "2026-12-04T19:05:00+01:00", "temperature": 21, "target": 60, "humidity": 18},
      {"at": "2026-12-04T19:15:00+01:00", "temperature": 34, "target": 60, "humidity": 14},
      {"at": "2026-12-04T19:25:00+01:00", "temperature": 47, "target": 60, "humidity": 12},
      {"at": "2026-12-04T19:40:00+01:00", "temperature": 60, "target": 60, "humidity": 22},
      {"at": "2026-12-04T19:50:00+01:00", "temperature": 61, "target": 60, "humidity": 38},
      {"at": "2026-12-04T20:05:00+01:00", "temperature": 60, "target": 60, "humidity": 46},
      {"at": "2026-12-04T20:20:00+01:00", "temperature": 60, "target": 60, "humidity": 48},
      {"at": "2026-12-04T20:30:00+01:00", "temperature": 59, "target": 60, "humidity": 47}
     ]}
    """

    static let devicesJSON = """
    [{"id": 1, "name": "iPhone von Anna", "person": "Anna", "last_seen": "2026-12-06T17:56:10+01:00", "is_me": true},
     {"id": 2, "name": "iPad Wohnzimmer", "person": "Ben", "last_seen": null, "is_me": false}]
    """
}

/// Preview passkeys: there is no passkey, so every start falls back to the PIN.
struct PreviewPasskeys: PasskeyAuthorizing {
    func assert(_ o: AssertionOptions) async throws -> String { throw PasskeyError.unavailable }
    func register(_ o: RegistrationOptions) async throws -> String { throw PasskeyError.unavailable }
}

/// In-memory bridge for previews: commands change the status the way the real bridge would answer.
actor PreviewBridge: BridgeAPI {
    private var current: StatusDTO
    private let reachable: Bool
    private var programList: [Program]
    private var deviceList: [DeviceDTO]

    init(status: StatusDTO, reachable: Bool) {
        current = status
        self.reachable = reachable
        programList = PreviewData.programs
        deviceList = PreviewData.devices
    }

    private func reply(_ change: (inout StatusDTO) -> Void = { _ in }) throws -> StatusDTO {
        guard reachable else { throw ClientError.unreachable("preview") }
        change(&current)
        current.updatedAt = .now
        return current
    }

    func status() async throws -> StatusDTO { try reply() }
    func setMode(_ mode: Mode) async throws -> StatusDTO {
        try reply { $0.mode = mode; $0.targetTemperature = $0.targets[mode] ?? mode.temperatureRange.lowerBound }
    }
    func setTemperature(_ value: Int) async throws -> StatusDTO {
        try reply { $0.targetTemperature = value; $0.targets[$0.mode] = value }
    }
    func setHumidity(_ level: Int) async throws -> StatusDTO { try reply { $0.humLevel = level } }
    func setIRLevel(_ level: Int) async throws -> StatusDTO { try reply { $0.irLevel = level } }
    func setBathingTime(set: Bool, hours: Int, minutes: Int) async throws -> StatusDTO {
        try reply { $0.bathingTime = BathingTime(set: set, hours: hours, minutes: minutes) }
    }
    func setLight(_ which: LightKind, on: Bool, brightness: Int) async throws -> StatusDTO {
        try reply { status in
            let state = LightState(on: on, brightness: brightness)
            if which == .main { status.light = state } else { status.sunset = state }
        }
    }
    func stop() async throws -> StatusDTO {
        // like Klafs: an offline cabin cannot be reached
        if current.state == .offline {
            throw ClientError.bridge(BridgeError(
                code: "klafs_rejected", detail: "Klafs hat den Befehl abgelehnt: Gerät/Sauna nicht verbunden"))
        }
        return try reply { $0.state = .off; $0.session = nil; $0.forecastReadyAt = nil; $0.remainingMinutes = nil; $0.scheduledStart = nil }
    }

    func startChallenge() async throws -> StartChallenge {
        StartChallenge(challengeID: "preview", expiresAt: .now.addingTimeInterval(60))
    }
    func start(challengeID: String, method: StartMethod, at: String?) async throws -> StatusDTO {
        // like the bridge: Klafs refuses the start until the cabin was checked at the panel again
        if current.cabinCheckRequired == true {
            throw ClientError.bridge(BridgeError(
                code: "cabin_check_required",
                detail: "Fernstart gesperrt: Die Freigabe der Sauna ist abgelaufen. Am Bedienteil „Kabinenkontrolle“ antippen, dann innerhalb von 30 Minuten die Saunatür öffnen, den Ofen prüfen und die Tür wieder schließen."))
        }
        return try reply { status in
            if let at {
                status.state = .scheduled
                status.scheduledStart = at
            } else {
                status.state = .heating
                status.forecastReadyAt = .now.addingTimeInterval(45 * 60)
            }
        }
    }

    func passkeyChallenge() async throws -> StartChallenge {
        StartChallenge(challengeID: "preview", expiresAt: .now.addingTimeInterval(60))
    }
    func passkeyOptions(challengeID: String, pin: String, userName: String) async throws -> String {
        throw ClientError.bridge(BridgeError(code: "preview", detail: "In der Vorschau nicht verfügbar."))
    }
    func registerPasskey(challengeID: String, credentialJSON: String) async throws -> Int { 1 }

    func programs() async throws -> [Program] { programList }
    func addProgram(name: String) async throws -> [Program] {
        programList.append(Program(
            id: UUID().uuidString, name: name, mode: current.mode, temperature: current.targetTemperature,
            humLevel: current.humLevel, irLevel: current.irLevel, isDefault: false))
        return programList
    }
    func renameProgram(id: String, name: String) async throws -> [Program] {
        if let i = programList.firstIndex(where: { $0.id == id }) { programList[i].name = name }
        return programList
    }
    func deleteProgram(id: String) async throws -> [Program] {
        programList.removeAll { $0.id == id }
        return programList
    }
    func selectProgram(id: String) async throws -> StatusDTO {
        guard let program = programList.first(where: { $0.id == id }) else {
            throw ClientError.decoding }
        return try reply { status in
            status.mode = program.mode
            status.targetTemperature = program.temperature
            status.targets[program.mode] = program.temperature
            status.humLevel = program.humLevel
            status.irLevel = program.irLevel
        }
    }

    func sessions(limit: Int) async throws -> [SessionSummary] { PreviewData.sessions }
    func session(id: Int) async throws -> SessionDetail {
        guard let detail = [PreviewData.sessionDetail, PreviewData.sanariumDetail].first(where: { $0.id == id }) else { throw ClientError.bridge(BridgeError(code: "not_found", detail: "Saunagang nicht gefunden."))
        }
        return detail
    }

    func pairingCode() async throws -> PairingCode { PreviewData.pairingCode }
    func devices() async throws -> [DeviceDTO] { deviceList }
    func revokeDevice(id: Int) async throws { deviceList.removeAll { $0.id == id } }
    func updatePush(apnsToken: String?, pushToStartToken: String?, activityToken: String?, prefs: [String: Bool]?) async throws {}
}
