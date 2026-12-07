import Foundation

/// Every public instance method of `BridgeClient`, so screens can be tested with a fake.
/// (The static `pair` is not part of it: it runs before any credentials exist.)
public protocol BridgeAPI: Sendable {
    func status() async throws -> StatusDTO
    func setMode(_ mode: Mode) async throws -> StatusDTO
    func setTemperature(_ value: Int) async throws -> StatusDTO
    func setHumidity(_ level: Int) async throws -> StatusDTO
    func setIRLevel(_ level: Int) async throws -> StatusDTO
    func setBathingTime(set: Bool, hours: Int, minutes: Int) async throws -> StatusDTO
    func setLight(_ which: LightKind, on: Bool, brightness: Int) async throws -> StatusDTO
    func stop() async throws -> StatusDTO

    func startChallenge() async throws -> StartChallenge
    func start(challengeID: String, method: StartMethod, at: String?) async throws -> StatusDTO

    func passkeyChallenge() async throws -> StartChallenge
    func passkeyOptions(challengeID: String, pin: String, userName: String) async throws -> String
    func registerPasskey(challengeID: String, credentialJSON: String) async throws -> Int

    func programs() async throws -> [Program]
    func addProgram(name: String) async throws -> [Program]
    func renameProgram(id: String, name: String) async throws -> [Program]
    func deleteProgram(id: String) async throws -> [Program]
    func selectProgram(id: String) async throws -> StatusDTO

    func sessions(limit: Int) async throws -> [SessionSummary]
    func session(id: Int) async throws -> SessionDetail

    func pairingCode() async throws -> PairingCode
    func devices() async throws -> [DeviceDTO]
    func revokeDevice(id: Int) async throws
    func updatePush(apnsToken: String?, pushToStartToken: String?, activityToken: String?, prefs: [String: Bool]?) async throws
}

public extension BridgeAPI {
    func sessions() async throws -> [SessionSummary] { try await sessions(limit: 50) }
}

extension BridgeClient: BridgeAPI {}

public extension BridgeAPI {
    /// Stop for callers without a model (the Live Activity's stop intent). The bridge has stopped when it
    /// answers 2xx, even if the answer cannot be read: that is success (nil), like `SaunaModel.stop()`.
    func stopIgnoringUnreadableReply() async throws -> StatusDTO? {
        do {
            return try await stop()
        } catch ClientError.decoding {
            return nil
        }
    }
}
