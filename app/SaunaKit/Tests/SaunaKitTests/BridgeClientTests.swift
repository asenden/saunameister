import Foundation
import Testing
@testable import SaunaKit

private func client(_ t: any HTTPTransport, token: String? = "TOK") -> BridgeClient {
    BridgeClient(token: { token }, transport: t)
}

@Suite struct BridgeClientTests {
    @Test func stopPostsWithBearer() async throws {
        let t = StubTransport(json: try fixture("status_off"))
        _ = try await BridgeClient(token: { "TOK" }, transport: t).stop()
        #expect(t.last.httpMethod == "POST" && t.last.url!.path == "/api/v1/control/stop")
        #expect(t.last.value(forHTTPHeaderField: "Authorization") == "Bearer TOK")
        #expect(t.last.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test func startWithPinBody() async throws {
        let t = StubTransport(json: try fixture("status_heating"))
        _ = try await client(t).start(challengeID: "c1", method: .pin("2468"), at: "18:30")
        #expect(t.lastJSON == ["challenge_id": "c1", "method": "pin", "pin": "2468", "at": "18:30"])
    }

    @Test func startWithPasskeyBodyOmitsAt() async throws {
        let t = StubTransport(json: try fixture("status_heating"))
        _ = try await client(t).start(challengeID: "c1", method: .passkey(credentialJSON: "{\"id\":1}"), at: nil)
        #expect(t.lastJSON == ["challenge_id": "c1", "method": "passkey", "credential": "{\"id\":1}"])
    }

    @Test func pushUpdateSendsOnlyGivenFields() async throws {
        let t = StubTransport(status: 204)
        try await client(t).updatePush(apnsToken: nil, pushToStartToken: "ab12", activityToken: nil, prefs: nil)
        #expect(t.lastJSON == ["push_to_start_token": "ab12"])
        #expect(t.last.httpMethod == "PUT" && t.last.url!.path == "/api/v1/devices/me/push")
    }

    @Test func pushUpdateSendsPrefs() async throws {
        let t = StubTransport(status: 204)
        try await client(t).updatePush(apnsToken: nil, pushToStartToken: nil, activityToken: nil, prefs: ["ready": false])
        #expect(t.lastJSON == ["prefs": ["ready": false] as [String: AnyHashable]])
    }

    @Test func mapsErrors() async throws {
        await #expect(throws: ClientError.unauthorized) {
            try await client(StubTransport(status: 401, json: #"{"error":"unauthorized","detail":"x"}"#)).status()
        }
        let proxy = await #expect(throws: ClientError.self) {
            try await client(StubTransport(status: 502, body: "<html>Bad Gateway</html>")).status()
        }
        #expect(proxy == .unreachable("<html>Bad Gateway</html>"))
        let e = await #expect(throws: ClientError.self) {
            try await client(StubTransport(status: 403, json: #"{"error":"wrong_pin","detail":"Falsche PIN. Noch 4 Versuche.","remaining_attempts":4}"#)).status()
        }
        #expect(e == .bridge(BridgeError(code: "wrong_pin", detail: "Falsche PIN. Noch 4 Versuche.", remainingAttempts: 4, until: nil)))
    }

    @Test func bridgeOwn502And503StayBridgeErrors() async {
        let e = await #expect(throws: ClientError.self) {
            try await client(StubTransport(status: 503, json: #"{"error":"no_data_yet","detail":"Noch keine Daten."}"#)).status()
        }
        #expect(e == .bridge(BridgeError(code: "no_data_yet", detail: "Noch keine Daten.")))
    }

    @Test func startLockedCarriesUntil() async throws {
        let t = StubTransport(status: 423, json: try fixtureString("error_start_locked"))
        let e = await #expect(throws: ClientError.self) { try await client(t).startChallenge() }
        guard case .bridge(let b)? = e else { Issue.record("expected bridge error"); return }
        #expect(b.code == "start_locked" && b.until != nil)
    }

    @Test func urlErrorIsUnreachable() async {
        let e = await #expect(throws: ClientError.self) {
            try await client(StubTransport(error: URLError(.notConnectedToInternet))).status()
        }
        guard case .unreachable? = e else { Issue.record("expected unreachable"); return }
    }

    @Test func cancelledURLRequestIsCancellation() async {
        await #expect(throws: CancellationError.self) {
            try await client(StubTransport(error: URLError(.cancelled))).status()
        }
    }

    @Test func cancelledTaskIsCancellation() async {
        await #expect(throws: CancellationError.self) {
            try await client(CancellingTransport()).status()
        }
    }

    @Test func undecodableSuccessBodyIsDecodingError() async {
        await #expect(throws: ClientError.decoding) {
            try await client(StubTransport(status: 200, body: "not json")).status()
        }
    }

    @Test func startChallengeKeepsPasskeyOptionsAsString() async throws {
        let json = #"{"challenge_id":"c9","expires_at":"2026-12-06T18:15:00+01:00","passkey_options":"{\"challenge\":\"x\"}"}"#
        let c = try await client(StubTransport(json: json)).startChallenge()
        #expect(c.challengeID == "c9")
        #expect(c.passkeyOptions == #"{"challenge":"x"}"#)
        let none = try await client(StubTransport(json: #"{"challenge_id":"c9","expires_at":"2026-12-06T18:15:00+01:00","passkey_options":null}"#)).startChallenge()
        #expect(none.passkeyOptions == nil)
    }

    @Test func passkeyOptionsReturnsRawBody() async throws {
        let t = StubTransport(json: #"{"rp":{"id":"x"}}"#)
        let s = try await client(t).passkeyOptions(challengeID: "c", pin: "1234", userName: "Anna")
        #expect(s == #"{"rp":{"id":"x"}}"#)
        #expect(t.lastJSON == ["challenge_id": "c", "pin": "1234", "user_name": "Anna"])
    }

    @Test func pairNeedsNoTokenAndReturnsCredentials() async throws {
        let t = StubTransport(json: #"{"device_id":7,"token":"SECRET"}"#)
        let r = try await BridgeClient.pair(baseURL: SaunaConfig.apiBase, code: "123456", deviceName: "iPhone", person: "Anna", transport: t)
        #expect(r.deviceID == 7 && r.token == "SECRET")
        #expect(t.last.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(t.last.url!.path == "/api/v1/pair")
        #expect(t.lastJSON == ["code": "123456", "device_name": "iPhone", "person": "Anna"])
    }

    @Test func revokeHandlesEmpty204() async throws {
        let t = StubTransport(status: 204)
        try await client(t).revokeDevice(id: 3)
        #expect(t.last.httpMethod == "DELETE" && t.last.url!.path == "/api/v1/devices/3")
    }

    @Test func sessionsQuery() async throws {
        let t = StubTransport(json: "[]")
        _ = try await client(t).sessions(limit: 10)
        #expect(t.last.url!.absoluteString.hasSuffix("/api/v1/sessions?limit=10"))
    }

    @Test func everyEndpointHitsDocumentedPath() async throws {
        let status = try fixtureString("status_off")
        let programs = try fixtureString("programs")
        let detail = try fixtureString("session_detail")
        let devices = try fixtureString("devices")
        let challenge = #"{"challenge_id":"c","expires_at":"2026-12-06T18:15:00+01:00","passkey_options":null}"#

        struct Row {
            let name: String
            let method: String
            let path: String
            let status: Int
            let body: String
            let call: @Sendable (BridgeClient) async throws -> Void
        }
        let rows: [Row] = [
            Row(name: "status", method: "GET", path: "/api/v1/status", status: 200, body: status) { _ = try await $0.status() },
            Row(name: "setMode", method: "POST", path: "/api/v1/control/mode", status: 200, body: status) { _ = try await $0.setMode(.sauna) },
            Row(name: "setTemperature", method: "POST", path: "/api/v1/control/temperature", status: 200, body: status) { _ = try await $0.setTemperature(80) },
            Row(name: "setHumidity", method: "POST", path: "/api/v1/control/humidity", status: 200, body: status) { _ = try await $0.setHumidity(5) },
            Row(name: "setIRLevel", method: "POST", path: "/api/v1/control/ir-level", status: 200, body: status) { _ = try await $0.setIRLevel(5) },
            Row(name: "setBathingTime", method: "POST", path: "/api/v1/control/bathing-time", status: 200, body: status) { _ = try await $0.setBathingTime(set: true, hours: 1, minutes: 30) },
            Row(name: "setLight", method: "POST", path: "/api/v1/control/light", status: 200, body: status) { _ = try await $0.setLight(.sunset, on: true, brightness: 3) },
            Row(name: "stop", method: "POST", path: "/api/v1/control/stop", status: 200, body: status) { _ = try await $0.stop() },
            Row(name: "startChallenge", method: "POST", path: "/api/v1/start/challenge", status: 200, body: challenge) { _ = try await $0.startChallenge() },
            Row(name: "start", method: "POST", path: "/api/v1/start", status: 200, body: status) { _ = try await $0.start(challengeID: "c", method: .pin("1"), at: nil) },
            Row(name: "passkeyChallenge", method: "POST", path: "/api/v1/passkeys/challenge", status: 200, body: challenge) { _ = try await $0.passkeyChallenge() },
            Row(name: "passkeyOptions", method: "POST", path: "/api/v1/passkeys/options", status: 200, body: "{}") { _ = try await $0.passkeyOptions(challengeID: "c", pin: "1", userName: "n") },
            Row(name: "registerPasskey", method: "POST", path: "/api/v1/passkeys", status: 200, body: #"{"passkey_id":4}"#) { _ = try await $0.registerPasskey(challengeID: "c", credentialJSON: "{}") },
            Row(name: "programs", method: "GET", path: "/api/v1/programs", status: 200, body: programs) { _ = try await $0.programs() },
            Row(name: "addProgram", method: "POST", path: "/api/v1/programs", status: 200, body: programs) { _ = try await $0.addProgram(name: "x") },
            Row(name: "renameProgram", method: "PATCH", path: "/api/v1/programs/abc-1", status: 200, body: programs) { _ = try await $0.renameProgram(id: "abc-1", name: "y") },
            Row(name: "deleteProgram", method: "DELETE", path: "/api/v1/programs/abc-1", status: 200, body: programs) { _ = try await $0.deleteProgram(id: "abc-1") },
            Row(name: "selectProgram", method: "POST", path: "/api/v1/programs/abc-1/select", status: 200, body: status) { _ = try await $0.selectProgram(id: "abc-1") },
            Row(name: "sessions", method: "GET", path: "/api/v1/sessions?limit=50", status: 200, body: "[]") { _ = try await $0.sessions() },
            Row(name: "session", method: "GET", path: "/api/v1/sessions/12", status: 200, body: detail) { _ = try await $0.session(id: 12) },
            Row(name: "pairingCode", method: "POST", path: "/api/v1/pairing-codes", status: 200,
                body: #"{"code":"123456","expires_at":"2026-12-06T18:15:00+01:00","qr_payload":"sauna://pair"}"#) { _ = try await $0.pairingCode() },
            Row(name: "devices", method: "GET", path: "/api/v1/devices", status: 200, body: devices) { _ = try await $0.devices() },
            Row(name: "revokeDevice", method: "DELETE", path: "/api/v1/devices/5", status: 204, body: "") { try await $0.revokeDevice(id: 5) },
            Row(name: "updatePush", method: "PUT", path: "/api/v1/devices/me/push", status: 204, body: "") {
                try await $0.updatePush(apnsToken: "aa", pushToStartToken: nil, activityToken: nil, prefs: nil)
            },
        ]
        for row in rows {
            let t = StubTransport(status: row.status, body: row.body)
            try await row.call(client(t))
            #expect(t.requests.count == 1, "\(row.name)")
            let url = t.last.url!
            let actual = url.path + (url.query.map { "?\($0)" } ?? "")
            #expect(t.last.httpMethod == row.method, "\(row.name) method")
            #expect(actual == row.path, "\(row.name) path")
            #expect(t.last.value(forHTTPHeaderField: "Authorization") == "Bearer TOK", "\(row.name) auth")
        }
    }
}

/// A transport whose request is cancelled with the surrounding task.
private struct CancellingTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw CancellationError() }
}
