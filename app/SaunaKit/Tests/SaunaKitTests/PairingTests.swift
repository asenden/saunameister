import Foundation
import Testing
@testable import SaunaKit

@Suite struct PairingTests {
    @Test func parsesBridgeQR() {
        #expect(PairingLink.parse(URL(string: "saunabridge://pair?host=sauna.jb23.myds.me&code=A5EJ-GE9W")!)
            == PairingLink(host: "sauna.jb23.myds.me", code: "A5EJ-GE9W"))
    }

    @Test func normalisesCodeToUpperCaseAndTrims() {
        let link = PairingLink.parse(URL(string: "saunabridge://pair?host=sauna.jb23.myds.me&code=%20a5ej-ge9w%20")!)
        #expect(link?.code == "A5EJ-GE9W")
    }

    @Test func baseURLUsesHostAndApiPath() {
        let link = PairingLink(host: "sauna.jb23.myds.me", code: "A5EJ-GE9W")
        #expect(link.baseURL.absoluteString == "https://sauna.jb23.myds.me/api/v1")
    }

    @Test(arguments: [
        "https://pair?host=x&code=y",
        "saunabridge://pair?host=x",
        "saunabridge://pair?code=y",
        "saunabridge://other?host=x&code=y",
        "saunabridge://pair?host=evil.com/x&code=y",
        "saunabridge://pair?host=&code=y",
        "saunabridge://pair?host=x&code=",
        "saunabridge://pair?host=x&code=%20",
        "saunabridge://pair?host=evil.com:8080&code=y",
        "saunabridge://pair?host=user@evil.com&code=y",
        "saunabridge://pair?host=evil.com%3Fa&code=y",
        "saunabridge://pair?host=evil.com%23a&code=y",
        "saunabridge://pair?host=evil.com%20x&code=y",
        "saunabridge://pair?host=ev_il.com&code=y",
        "saunabridge://pair?host=.evil.com&code=y",
    ])
    func rejectsMalformed(_ s: String) {
        #expect(PairingLink.parse(URL(string: s)!) == nil)
    }

    /// The bridge host is pinned to the passkey relying party: a link can never redirect pairing.
    @Test(arguments: [
        "sauna.example.org",
        "evil.com",
        "other.jb23.myds.me",
        "sauna.jb23.myds.me.evil.com",
        "jb23.myds.me",
    ])
    func rejectsOtherValidHosts(_ host: String) {
        #expect(PairingLink.parse(URL(string: "saunabridge://pair?host=\(host)&code=A5EJ-GE9W")!) == nil)
    }

    @Test func acceptsPinnedHostInAnyCase() {
        #expect(PairingLink.parse(URL(string: "saunabridge://pair?host=SAUNA.JB23.MYDS.ME&code=a5ej")!)
            == PairingLink(host: SaunaConfig.relyingParty, code: "A5EJ"))
    }

    @Test func inMemoryStoreRoundTrip() throws {
        let store = InMemoryCredentialStore()
        #expect(store.load() == nil)
        let creds = Credentials(deviceID: 7, token: "tok", host: "sauna.jb23.myds.me")
        try store.save(creds)
        #expect(store.load() == creds)
        store.clear()
        #expect(store.load() == nil)
    }

    @Test func credentialsCodableRoundTrip() throws {
        let creds = Credentials(deviceID: 1, token: "t", host: "h.example")
        let data = try JSONEncoder().encode(creds)
        #expect(try JSONDecoder().decode(Credentials.self, from: data) == creds)
    }
}

@Suite struct RepairingTests {
    let old = Credentials(deviceID: 3, token: "old", host: "sauna.jb23.myds.me")
    let new = Credentials(deviceID: 9, token: "new", host: "sauna.jb23.myds.me")

    @Test func replacedDeviceIsTheOldRowOnTheSameBridge() {
        #expect(Repairing.replacedDeviceID(old: old, new: new) == 3)
    }

    @Test func nothingReplacedOnFirstPairingSameRowOrOtherHost() {
        #expect(Repairing.replacedDeviceID(old: nil, new: new) == nil)
        #expect(Repairing.replacedDeviceID(old: Credentials(deviceID: 9, token: "x", host: new.host), new: new) == nil)
        // An id from another bridge means nothing here: never revoke it on this one.
        #expect(Repairing.replacedDeviceID(old: Credentials(deviceID: 3, token: "x", host: "other.example"), new: new) == nil)
    }

    @Test func revokesTheReplacedRow() async {
        let api = FakeBridge()
        await Repairing.revokeReplaced(old: old, new: new, api: api)
        #expect(api.revokedDevices == [3])
    }

    @Test func revokeFailureIsIgnored() async {
        let api = FakeBridge()
        api.failNext("revokeDevice", .unreachable("offline"))
        await Repairing.revokeReplaced(old: old, new: new, api: api)
        #expect(api.calls == ["revokeDevice(3)"])
    }

    @Test func firstPairingRevokesNothing() async {
        let api = FakeBridge()
        await Repairing.revokeReplaced(old: nil, new: new, api: api)
        #expect(api.calls.isEmpty)
    }
}
