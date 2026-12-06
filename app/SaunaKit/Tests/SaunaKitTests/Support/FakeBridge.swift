import Foundation
import Synchronization
@testable import SaunaKit

/// Shared `BridgeAPI` test double (Tasks 6, 7, 8, 10 extend this one).
///
/// - `calls` records one entry per invocation, in order, as `name` or `name(arg,...)`:
///   `status`, `stop`, `setMode(sanarium)`, `setTemperature(100)`, `setHumidity(5)`, `setIRLevel(5)`,
///   `setBathingTime(true,1,30)`, `setLight(main,on=true,brightness=10)`, `selectProgram(id)`, ...
///   A call is recorded before it fails or hangs.
/// - `status` is what every status-returning method answers (default: decoded `status_off`).
/// - `failNext("stop", error)` makes the next call of that bare method name throw (queued, FIFO).
/// - `hang("setTemperature", true)` / `hangSetTemperature` suspend that method until cancelled or until
///   `hang(method, false)` releases it (a released call then answers with the status as of its start).
/// - `challenges` is a queue: successive `startChallenge()`/`passkeyChallenge()` calls take its ids in order
///   (`challenge-1` once it is empty). Start challenges carry `passkeyOptions`, registration challenges never do.
/// - `startCalls` records every `start` request (before it fails); `registrationOptions` is what
///   `passkeyOptions(challengeID:pin:userName:)` answers.
final class FakeBridge: BridgeAPI, Sendable {
    struct StartCall: Equatable {
        var challengeID: String
        var method: StartMethod
        var at: String?
    }

    private struct State {
        var calls: [String] = []
        var status: StatusDTO
        var challenges: [String]
        var passkeyOptions: String?
        var registrationOptions = "{}"
        var startCalls: [StartCall] = []
        var failures: [String: [ClientError]] = [:]
        var hanging: Set<String> = []
    }
    private let state: Mutex<State>

    init(status: StatusDTO? = nil, challenges: [String] = [], passkeyOptions: String? = nil) {
        let initial = status ?? (try! statusFixture("status_off"))
        state = Mutex(State(status: initial, challenges: challenges, passkeyOptions: passkeyOptions))
    }

    // MARK: configuration & inspection

    var calls: [String] { state.withLock { $0.calls } }

    var status: StatusDTO {
        get { state.withLock { $0.status } }
        set { state.withLock { $0.status = newValue } }
    }

    var passkeyOptions: String? {
        get { state.withLock { $0.passkeyOptions } }
        set { state.withLock { $0.passkeyOptions = newValue } }
    }

    var registrationOptions: String {
        get { state.withLock { $0.registrationOptions } }
        set { state.withLock { $0.registrationOptions = newValue } }
    }

    var startCalls: [StartCall] { state.withLock { $0.startCalls } }

    func failNext(_ method: String, _ error: ClientError) {
        state.withLock { $0.failures[method, default: []].append(error) }
    }

    func hang(_ method: String, _ on: Bool = true) {
        state.withLock { if on { $0.hanging.insert(method) } else { $0.hanging.remove(method) } }
    }

    var hangSetTemperature: Bool {
        get { state.withLock { $0.hanging.contains("setTemperature") } }
        set { hang("setTemperature", newValue) }
    }

    /// Records the call, then honours hang and queued failures.
    private func enter(_ method: String, _ args: String = "") async throws {
        let (hangs, failure) = state.withLock { s -> (Bool, ClientError?) in
            s.calls.append(args.isEmpty ? method : "\(method)(\(args))")
            let failure = s.failures[method]?.isEmpty == false ? s.failures[method]!.removeFirst() : nil
            return (s.hanging.contains(method), failure)
        }
        if hangs {
            while state.withLock({ $0.hanging.contains(method) }) { try await Task.sleep(for: .milliseconds(2)) }
        }
        if let failure { throw failure }
    }

    private func statusReply(_ method: String, _ args: String = "") async throws -> StatusDTO {
        let reply = status
        try await enter(method, args)
        return reply
    }

    // MARK: status & control

    func status() async throws -> StatusDTO { try await statusReply("status") }
    func setMode(_ mode: Mode) async throws -> StatusDTO { try await statusReply("setMode", mode.rawValue) }
    func setTemperature(_ value: Int) async throws -> StatusDTO { try await statusReply("setTemperature", "\(value)") }
    func setHumidity(_ level: Int) async throws -> StatusDTO { try await statusReply("setHumidity", "\(level)") }
    func setIRLevel(_ level: Int) async throws -> StatusDTO { try await statusReply("setIRLevel", "\(level)") }
    func setBathingTime(set: Bool, hours: Int, minutes: Int) async throws -> StatusDTO {
        try await statusReply("setBathingTime", "\(set),\(hours),\(minutes)")
    }
    func setLight(_ which: LightKind, on: Bool, brightness: Int) async throws -> StatusDTO {
        try await statusReply("setLight", "\(which.rawValue),on=\(on),brightness=\(brightness)")
    }
    func stop() async throws -> StatusDTO { try await statusReply("stop") }

    // MARK: guarded start

    private func nextChallenge(withOptions: Bool) -> StartChallenge {
        state.withLock { s in
            let id = s.challenges.isEmpty ? "challenge-1" : s.challenges.removeFirst()
            return StartChallenge(
                challengeID: id,
                expiresAt: Date(timeIntervalSince1970: 4_000_000_000),
                passkeyOptions: withOptions ? s.passkeyOptions : nil
            )
        }
    }

    func startChallenge() async throws -> StartChallenge {
        try await enter("startChallenge")
        return nextChallenge(withOptions: true)
    }
    func start(challengeID: String, method: StartMethod, at: String?) async throws -> StatusDTO {
        state.withLock { $0.startCalls.append(StartCall(challengeID: challengeID, method: method, at: at)) }
        return try await statusReply("start", challengeID)
    }

    // MARK: passkey registration

    func passkeyChallenge() async throws -> StartChallenge {
        try await enter("passkeyChallenge")
        return nextChallenge(withOptions: false)
    }
    func passkeyOptions(challengeID: String, pin: String, userName: String) async throws -> String {
        try await enter("passkeyOptions", challengeID)
        return registrationOptions
    }
    func registerPasskey(challengeID: String, credentialJSON: String) async throws -> Int {
        try await enter("registerPasskey", challengeID)
        return 1
    }

    // MARK: programs

    func programs() async throws -> [Program] { try await enter("programs"); return [] }
    func addProgram(name: String) async throws -> [Program] { try await enter("addProgram", name); return [] }
    func renameProgram(id: String, name: String) async throws -> [Program] {
        try await enter("renameProgram", id); return []
    }
    func deleteProgram(id: String) async throws -> [Program] { try await enter("deleteProgram", id); return [] }
    func selectProgram(id: String) async throws -> StatusDTO { try await statusReply("selectProgram", id) }

    // MARK: history

    func sessions(limit: Int) async throws -> [SessionSummary] { try await enter("sessions", "\(limit)"); return [] }
    func session(id: Int) async throws -> SessionDetail {
        try await enter("session", "\(id)")
        throw ClientError.decoding
    }

    // MARK: pairing & devices

    func pairingCode() async throws -> PairingCode {
        try await enter("pairingCode")
        return PairingCode(code: "123456", expiresAt: Date(timeIntervalSince1970: 4_000_000_000), qrPayload: "")
    }
    func devices() async throws -> [DeviceDTO] { try await enter("devices"); return [] }
    func revokeDevice(id: Int) async throws { try await enter("revokeDevice", "\(id)") }
    func updatePush(apnsToken: String?, pushToStartToken: String?, activityToken: String?, prefs: [String: Bool]?) async throws {
        try await enter("updatePush")
    }
}
