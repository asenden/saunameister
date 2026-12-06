import Foundation

public enum ClientError: Error, Equatable {
    case unauthorized
    case bridge(BridgeError)
    case unreachable(String)
    case decoding
}

public actor BridgeClient {
    private let baseURL: URL
    private let token: @Sendable () -> String?
    private let transport: HTTPTransport

    public init(
        baseURL: URL = SaunaConfig.apiBase,
        token: @escaping @Sendable () -> String?,
        transport: HTTPTransport = URLSessionTransport()
    ) {
        self.baseURL = baseURL
        self.token = token
        self.transport = transport
    }

    // MARK: status & control

    public func status() async throws -> StatusDTO { try await get("/status") }

    public func setMode(_ mode: Mode) async throws -> StatusDTO {
        try await post("/control/mode", ["mode": mode.rawValue])
    }

    public func setTemperature(_ value: Int) async throws -> StatusDTO {
        try await post("/control/temperature", ["temperature": value])
    }

    public func setHumidity(_ level: Int) async throws -> StatusDTO {
        try await post("/control/humidity", ["level": level])
    }

    public func setIRLevel(_ level: Int) async throws -> StatusDTO {
        try await post("/control/ir-level", ["level": level])
    }

    public func setBathingTime(set: Bool, hours: Int, minutes: Int) async throws -> StatusDTO {
        try await post("/control/bathing-time", ["set": set, "hours": hours, "minutes": minutes])
    }

    public func setLight(_ which: LightKind, on: Bool, brightness: Int) async throws -> StatusDTO {
        try await post("/control/light", ["light": which.rawValue, "on": on, "brightness": brightness])
    }

    public func stop() async throws -> StatusDTO { try await post("/control/stop", nil) }

    // MARK: guarded start

    public func startChallenge() async throws -> StartChallenge { try await post("/start/challenge", nil) }

    public func start(challengeID: String, method: StartMethod, at: String?) async throws -> StatusDTO {
        var body: [String: any Sendable] = ["challenge_id": challengeID]
        switch method {
        case .pin(let pin):
            body["method"] = "pin"
            body["pin"] = pin
        case .passkey(let credentialJSON):
            body["method"] = "passkey"
            body["credential"] = credentialJSON
        }
        if let at { body["at"] = at }
        return try await post("/start", body)
    }

    // MARK: passkey registration

    public func passkeyChallenge() async throws -> StartChallenge { try await post("/passkeys/challenge", nil) }

    /// Returns the raw WebAuthn registration options JSON.
    public func passkeyOptions(challengeID: String, pin: String, userName: String) async throws -> String {
        let data = try await perform(
            "POST", "/passkeys/options",
            ["challenge_id": challengeID, "pin": pin, "user_name": userName])
        return String(decoding: data, as: UTF8.self)
    }

    public func registerPasskey(challengeID: String, credentialJSON: String) async throws -> Int {
        struct Reply: Decodable { let passkey_id: Int }
        let reply: Reply = try await post("/passkeys", ["challenge_id": challengeID, "credential": credentialJSON])
        return reply.passkey_id
    }

    // MARK: programs

    public func programs() async throws -> [Program] { try await get("/programs") }

    public func addProgram(name: String) async throws -> [Program] {
        try await post("/programs", ["name": name])
    }

    public func renameProgram(id: String, name: String) async throws -> [Program] {
        try decode(try await perform("PATCH", "/programs/\(Self.escape(id))", ["name": name]))
    }

    public func deleteProgram(id: String) async throws -> [Program] {
        try decode(try await perform("DELETE", "/programs/\(Self.escape(id))", nil))
    }

    public func selectProgram(id: String) async throws -> StatusDTO {
        try await post("/programs/\(Self.escape(id))/select", nil)
    }

    // MARK: history

    public func sessions(limit: Int = 50) async throws -> [SessionSummary] {
        try await get("/sessions?limit=\(limit)")
    }

    public func session(id: Int) async throws -> SessionDetail { try await get("/sessions/\(id)") }

    // MARK: pairing & devices

    public func pairingCode() async throws -> PairingCode { try await post("/pairing-codes", nil) }

    public func devices() async throws -> [DeviceDTO] { try await get("/devices") }

    public func revokeDevice(id: Int) async throws {
        _ = try await perform("DELETE", "/devices/\(id)", nil)
    }

    public func updatePush(apnsToken: String?, pushToStartToken: String?, activityToken: String?, prefs: [String: Bool]?) async throws {
        var body: [String: any Sendable] = [:]
        if let apnsToken { body["apns_token"] = apnsToken }
        if let pushToStartToken { body["push_to_start_token"] = pushToStartToken }
        if let activityToken { body["activity_token"] = activityToken }
        if let prefs { body["prefs"] = prefs }
        _ = try await perform("PUT", "/devices/me/push", body)
    }

    // MARK: pairing (no token)

    public static func pair(
        baseURL: URL = SaunaConfig.apiBase,
        code: String,
        deviceName: String,
        person: String,
        transport: HTTPTransport = URLSessionTransport()
    ) async throws -> (deviceID: Int, token: String) {
        struct Reply: Decodable { let device_id: Int; let token: String }
        let data = try await execute(
            baseURL: baseURL, token: nil, transport: transport, method: "POST", path: "/pair",
            body: ["code": code, "device_name": deviceName, "person": person])
        guard let reply = try? JSONDecoder.bridge.decode(Reply.self, from: data) else { throw ClientError.decoding }
        return (reply.device_id, reply.token)
    }

    // MARK: plumbing

    private static func escape(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? segment
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        try decode(try await perform("GET", path, nil))
    }

    private func post<T: Decodable>(_ path: String, _ body: [String: any Sendable]?) async throws -> T {
        try decode(try await perform("POST", path, body))
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder.bridge.decode(T.self, from: data) } catch { throw ClientError.decoding }
    }

    private func perform(_ method: String, _ path: String, _ body: [String: any Sendable]?) async throws -> Data {
        try await Self.execute(
            baseURL: baseURL, token: token(), transport: transport, method: method, path: path, body: body)
    }

    private static func execute(
        baseURL: URL, token: String?, transport: HTTPTransport,
        method: String, path: String, body: [String: any Sendable]?
    ) async throws -> Data {
        guard let url = URL(string: baseURL.absoluteString + path) else { throw ClientError.unreachable(path) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) }

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()   // the calling task was cancelled: not a connection problem
        } catch {
            throw ClientError.unreachable((error as? URLError)?.localizedDescription ?? error.localizedDescription)
        }

        switch response.statusCode {
        case 200..<300:
            return data
        case 401:
            throw ClientError.unauthorized
        default:
            if let e = try? JSONDecoder.bridge.decode(BridgeError.self, from: data) { throw ClientError.bridge(e) }
            let text = String(decoding: data, as: UTF8.self)
            throw ClientError.unreachable(text.isEmpty ? "HTTP \(response.statusCode)" : text)
        }
    }
}
