import Foundation
import Testing
@testable import SaunaKit

// Fixtures `passkey_options.json` and `passkey_registration_options.json` were generated once with the
// bridge's py_webauthn (fixed challenges 0xE0...0xFF and 0xC0...0xDF, so the base64url contains '-' and '_'):
//
// cd bridge && F=../app/SaunaKit/Tests/SaunaKitTests/Fixtures && uv run python -c '
// import json, sys
// from webauthn import generate_authentication_options, generate_registration_options, options_to_json
// from webauthn.helpers.structs import AuthenticatorSelectionCriteria, ResidentKeyRequirement, UserVerificationRequirement
// open(sys.argv[1], "w").write(options_to_json(generate_authentication_options(rp_id="sauna.jb23.myds.me", challenge=bytes(range(0xE0, 0x100)), user_verification=UserVerificationRequirement.REQUIRED)) + "\n")
// d = json.loads(options_to_json(generate_registration_options(rp_id="sauna.jb23.myds.me", rp_name="Sauna", user_id=b"1", user_name="iPhone", user_display_name="iPhone", challenge=bytes(range(0xC0, 0xE0)), authenticator_selection=AuthenticatorSelectionCriteria(resident_key=ResidentKeyRequirement.REQUIRED, user_verification=UserVerificationRequirement.REQUIRED))))
// d["challenge_id"] = "reg-1"
// open(sys.argv[2], "w").write(json.dumps(d) + "\n")
// ' $F/passkey_options.json $F/passkey_registration_options.json

private func jsonObject(_ string: String) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(string.utf8)) as? [String: Any])
}

private func bridgeError(_ fixtureName: String) throws -> ClientError {
    .bridge(try JSONDecoder.bridge.decode(BridgeError.self, from: fixture(fixtureName)))
}

private let invalidChallenge = ClientError.bridge(
    BridgeError(code: "invalid_challenge", detail: "Anfrage abgelaufen oder schon verwendet. Bitte erneut.")
)

// MARK: - WebAuthn JSON

@Suite struct WebAuthnJSONTests {
    @Test func base64URLRoundTrip() throws {
        let bytes = Data([0xFB, 0xFF, 0xBF, 0x00, 0x3E, 0x3F])
        let encoded = Base64URL.encode(bytes)
        #expect(!encoded.contains("+") && !encoded.contains("/") && !encoded.contains("="))
        #expect(Base64URL.decode(encoded) == bytes)
        for length in 0...5 {
            let x = Data((0..<length).map { UInt8(0xF0 + $0) })
            #expect(Base64URL.decode(Base64URL.encode(x)) == x)
        }
        #expect(Base64URL.decode("-_8") == Data([0xFB, 0xFF]))   // unpadded input
        #expect(Base64URL.decode("+/8=") == nil)                 // plain base64 is not base64url
    }

    @Test func parsesBridgeAssertionOptions() throws {
        let o = try AssertionOptions.parse(try fixtureString("passkey_options"))
        #expect(o.rpID == "sauna.jb23.myds.me")
        #expect(o.challenge == Data(0xE0...0xFF))
    }

    @Test func parsesBridgeRegistrationOptions() throws {
        let o = try RegistrationOptions.parse(try fixtureString("passkey_registration_options"))
        #expect(o.rpID == "sauna.jb23.myds.me")
        #expect(o.challenge == Data(0xC0...0xDF))
        #expect(o.userID == Data("1".utf8))
        #expect(o.userName == "iPhone")
        #expect(o.challengeID == "reg-1")
    }

    @Test func rejectsMalformedOptions() {
        #expect(throws: (any Error).self) { try AssertionOptions.parse(#"{"rpId":"sauna.jb23.myds.me"}"#) }
        #expect(throws: (any Error).self) { try AssertionOptions.parse(#"{"challenge":"+/8=","rpId":"x"}"#) }
        #expect(throws: (any Error).self) { try RegistrationOptions.parse(#"{"challenge":"AA"}"#) }
    }

    @Test func assertionJSONShape() throws {
        let json = WebAuthnJSON.assertion(
            credentialID: Data([0xFB, 0xFF, 0x01]), clientDataJSON: Data("{}".utf8),
            authenticatorData: Data([1, 2, 3]), signature: Data([4, 5]), userHandle: Data("1".utf8)
        )
        let o = try jsonObject(json)
        #expect(o["id"] as? String == "-_8B")
        #expect(o["rawId"] as? String == "-_8B")
        #expect(o["type"] as? String == "public-key")
        #expect(o["authenticatorAttachment"] as? String == "platform")
        #expect((o["clientExtensionResults"] as? [String: Any])?.isEmpty == true)
        let r = try #require(o["response"] as? [String: Any])
        #expect(r["clientDataJSON"] as? String == "e30")
        #expect(r["authenticatorData"] as? String == "AQID")
        #expect(r["signature"] as? String == "BAU")
        #expect(r["userHandle"] as? String == "MQ")

        let anonymous = WebAuthnJSON.assertion(
            credentialID: Data([1]), clientDataJSON: Data(), authenticatorData: Data(), signature: Data(), userHandle: nil
        )
        #expect(try #require(try jsonObject(anonymous)["response"] as? [String: Any])["userHandle"] == nil)
    }

    @Test func registrationJSONShape() throws {
        let json = WebAuthnJSON.registration(
            credentialID: Data([0xFB, 0xFF, 0x01]), clientDataJSON: Data("{}".utf8), attestationObject: Data([0xA0])
        )
        let o = try jsonObject(json)
        #expect(o["id"] as? String == "-_8B")
        #expect(o["rawId"] as? String == "-_8B")
        #expect(o["type"] as? String == "public-key")
        #expect(o["authenticatorAttachment"] as? String == "platform")
        #expect((o["clientExtensionResults"] as? [String: Any])?.isEmpty == true)
        let r = try #require(o["response"] as? [String: Any])
        #expect(r["clientDataJSON"] as? String == "e30")
        #expect(r["attestationObject"] as? String == "oA")
    }
}

// MARK: - Start flow

@MainActor @Suite struct StartCoordinatorTests {
    let credential = #"{"id":"credential"}"#

    @Test func passkeyCancelFallsBackToPinWithFreshChallenge() async throws {
        let api = FakeBridge(challenges: ["c1", "c2"], passkeyOptions: try fixtureString("passkey_options"))
        let c = StartCoordinator(api: api, passkeys: FakePasskeys(result: .failure(PasskeyError.cancelled)))
        await c.start(at: nil); #expect(c.phase == .needsPin(message: nil))
        await c.submitPin("2468")
        #expect(api.startCalls == [.init(challengeID: "c2", method: .pin("2468"), at: nil)])
        #expect(c.phase == .done(api.status))
    }

    @Test(arguments: [PasskeyError.cancelled, .unavailable])
    func passkeyFailureNeedsPin(_ error: PasskeyError) async throws {
        let api = FakeBridge(challenges: ["c1"], passkeyOptions: try fixtureString("passkey_options"))
        let c = StartCoordinator(api: api, passkeys: FakePasskeys(result: .failure(error)))
        await c.start(at: nil)
        #expect(c.phase == .needsPin(message: nil))
        #expect(api.startCalls.isEmpty)
    }

    @Test func foreignRelyingPartyFallsBackToPinWithoutCeremony() async throws {
        let foreign = try fixtureString("passkey_options").replacingOccurrences(of: "sauna.jb23.myds.me", with: "evil.com")
        let api = FakeBridge(challenges: ["c1"], passkeyOptions: foreign)
        let passkeys = FakePasskeys(result: .success(credential))
        let c = StartCoordinator(api: api, passkeys: passkeys)
        await c.start(at: nil)
        #expect(c.phase == .needsPin(message: nil))
        #expect(passkeys.assertions.isEmpty)
        #expect(api.startCalls.isEmpty)
    }

    @Test func passkeySuccessStarts() async throws {
        let api = FakeBridge(challenges: ["c1"], passkeyOptions: try fixtureString("passkey_options"))
        let passkeys = FakePasskeys(result: .success(credential))
        let c = StartCoordinator(api: api, passkeys: passkeys)
        await c.start(at: nil)
        #expect(api.startCalls == [.init(challengeID: "c1", method: .passkey(credentialJSON: credential), at: nil)])
        #expect(passkeys.assertions.map(\.challenge) == [Data(0xE0...0xFF)])
        #expect(passkeys.assertions.map(\.rpID) == ["sauna.jb23.myds.me"])
        #expect(c.phase == .done(api.status))
    }

    @Test func withoutPasskeyGoesStraightToPin() async {
        let api = FakeBridge(challenges: ["c1", "c2"])
        let passkeys = FakePasskeys()
        let c = StartCoordinator(api: api, passkeys: passkeys)
        await c.start(at: "18:30")
        #expect(c.phase == .needsPin(message: nil))
        #expect(passkeys.assertions.isEmpty)
        #expect(api.startCalls.isEmpty)
        await c.submitPin("2468")
        #expect(api.startCalls == [.init(challengeID: "c2", method: .pin("2468"), at: "18:30")])
    }

    @Test func passkeyInvalidFallsBackToPin() async throws {
        let api = FakeBridge(challenges: ["c1", "c2"], passkeyOptions: try fixtureString("passkey_options"))
        api.failNext("start", .bridge(BridgeError(code: "passkey_invalid", detail: "Passkey konnte nicht bestätigt werden.")))
        let c = StartCoordinator(api: api, passkeys: FakePasskeys(result: .success(credential)))
        await c.start(at: nil)
        #expect(c.phase == .needsPin(message: nil))
        await c.submitPin("2468")
        #expect(api.startCalls.last == .init(challengeID: "c2", method: .pin("2468"), at: nil))
        #expect(c.phase == .done(api.status))
    }

    @Test func wrongPinShowsRemainingAttempts() async throws {
        let api = FakeBridge(challenges: ["c1", "c2"])
        api.failNext("start", try bridgeError("error_wrong_pin"))
        let c = StartCoordinator(api: api, passkeys: FakePasskeys())
        await c.start(at: nil)
        await c.submitPin("1111")
        #expect(c.phase == .needsPin(message: "Falsche PIN. Noch 4 Versuche."))
    }

    @Test func lockedShowsUntil() async throws {
        let api = FakeBridge(challenges: ["c1", "c2"])
        api.failNext("start", try bridgeError("error_start_locked"))
        let c = StartCoordinator(api: api, passkeys: FakePasskeys())
        await c.start(at: nil)
        await c.submitPin("1111")
        let until = try Date("2026-12-06T18:15:00+01:00", strategy: .iso8601)
        #expect(c.phase == .locked(until: until))
    }

    @Test func lockedWithoutUntilFails() async {
        let api = FakeBridge()
        api.failNext("startChallenge", .bridge(BridgeError(code: "start_locked", detail: "Starten gesperrt.")))
        let c = StartCoordinator(api: api, passkeys: FakePasskeys())
        await c.start(at: nil)
        #expect(c.phase == .failed("Starten gesperrt."))
    }

    @Test func scheduledStartPassesTime() async throws {
        let api = FakeBridge(challenges: ["c1"], passkeyOptions: try fixtureString("passkey_options"))
        let c = StartCoordinator(api: api, passkeys: FakePasskeys(result: .success(credential)))
        await c.start(at: "18:30")
        #expect(api.startCalls.map(\.at) == ["18:30"])
        #expect(c.phase == .done(api.status))
    }

    @Test func invalidChallengeRetriesPinOnceWithNewChallenge() async {
        let api = FakeBridge(challenges: ["c1", "c2", "c3"])
        api.failNext("start", invalidChallenge)
        let c = StartCoordinator(api: api, passkeys: FakePasskeys())
        await c.start(at: nil)
        await c.submitPin("2468")
        #expect(api.startCalls == [
            .init(challengeID: "c2", method: .pin("2468"), at: nil),
            .init(challengeID: "c3", method: .pin("2468"), at: nil),
        ])
        #expect(c.phase == .done(api.status))
    }

    @Test func invalidChallengeRetriesPasskeyWithNewOptions() async throws {
        let api = FakeBridge(challenges: ["c1", "c2"], passkeyOptions: try fixtureString("passkey_options"))
        api.failNext("start", invalidChallenge)
        let passkeys = FakePasskeys(result: .success(credential))
        let c = StartCoordinator(api: api, passkeys: passkeys)
        await c.start(at: "07:05")
        #expect(passkeys.assertions.count == 2)
        #expect(api.startCalls == [
            .init(challengeID: "c1", method: .passkey(credentialJSON: credential), at: "07:05"),
            .init(challengeID: "c2", method: .passkey(credentialJSON: credential), at: "07:05"),
        ])
        #expect(c.phase == .done(api.status))
    }

    @Test func invalidChallengeTwiceFails() async {
        let api = FakeBridge(challenges: ["c1", "c2", "c3", "c4"])
        api.failNext("start", invalidChallenge)
        api.failNext("start", invalidChallenge)
        let c = StartCoordinator(api: api, passkeys: FakePasskeys())
        await c.start(at: nil)
        await c.submitPin("2468")
        #expect(api.startCalls.map(\.challengeID) == ["c2", "c3"])
        #expect(c.phase == .failed("Anfrage abgelaufen oder schon verwendet. Bitte erneut."))
    }

    @Test(arguments: ["", "12a4", " 2468", "２４６８"])
    func malformedPinIsRejectedLocally(_ pin: String) async {
        let api = FakeBridge(challenges: ["c1", "c2"])
        let c = StartCoordinator(api: api, passkeys: FakePasskeys())
        await c.start(at: nil)
        let callsBefore = api.calls
        await c.submitPin(pin)
        #expect(c.phase == .needsPin(message: "Bitte PIN eingeben."))
        #expect(api.calls == callsBefore)
    }

    @Test(arguments: [
        (ClientError.unreachable("<html>Bad Gateway</html>"), "Dienst nicht erreichbar"),
        (.unauthorized, "Gerät nicht mehr gekoppelt."),
        (.decoding, "Unerwartete Antwort vom Dienst"),
        (.bridge(BridgeError(code: "klafs_login_failed", detail: "Klafs-Anmeldung fehlgeschlagen.")), "Klafs-Anmeldung fehlgeschlagen."),
    ])
    func errorsFail(_ error: ClientError, _ message: String) async {
        let api = FakeBridge(challenges: ["c1", "c2"])
        api.failNext("start", error)
        let c = StartCoordinator(api: api, passkeys: FakePasskeys())
        await c.start(at: nil)
        await c.submitPin("2468")
        #expect(c.phase == .failed(message))
    }

    @Test func unparsableOptionsFail() async {
        let api = FakeBridge(challenges: ["c1"], passkeyOptions: "not json")
        let passkeys = FakePasskeys()
        let c = StartCoordinator(api: api, passkeys: passkeys)
        await c.start(at: nil)
        #expect(c.phase == .failed("Unerwartete Antwort vom Dienst"))
        #expect(passkeys.assertions.isEmpty)
    }

    @Test func cancelReturnsToIdle() async {
        let api = FakeBridge(challenges: ["c1"])
        let c = StartCoordinator(api: api, passkeys: FakePasskeys())
        #expect(c.phase == .idle)
        await c.start(at: nil)
        #expect(c.phase == .needsPin(message: nil))
        c.cancel()
        #expect(c.phase == .idle)
    }

    @Test func cancelWhileStartingDropsTheAnswer() async {
        let api = FakeBridge(challenges: ["c1", "c2"])
        let c = StartCoordinator(api: api, passkeys: FakePasskeys())
        await c.start(at: nil)
        api.hang("start")
        let submit = Task { await c.submitPin("2468") }
        while api.startCalls.isEmpty { await Task.yield() }
        #expect(c.phase == .authorizing)
        c.cancel()
        api.hang("start", false)
        await submit.value
        #expect(c.phase == .idle)
    }
}
