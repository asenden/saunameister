import Foundation
import Testing
@testable import SaunaKit

@Suite struct PushTokenSyncTests {
    @Test func pushTokensAreUploadedOnLaunch() async {
        let api = FakeBridge(); let s = PushTokenSync(api: api)
        await s.apnsToken(Data([0xAB, 0x01])); await s.pushToStartToken(Data([0xCD]))
        #expect(api.pushUpdates == [.init(apnsToken: "ab01"), .init(pushToStartToken: "cd")])
    }

    @Test func identicalTokenNotResent() async {
        let api = FakeBridge(); let s = PushTokenSync(api: api)
        await s.activityToken(Data([0x0F, 0xA0]))
        await s.activityToken(Data([0x0F, 0xA0]))
        #expect(api.pushUpdates == [.init(activityToken: "0fa0")])
        // a new token of the same kind is sent; the dedupe is per kind
        await s.activityToken(Data([0x10]))
        await s.apnsToken(Data([0x10]))
        #expect(api.pushUpdates == [.init(activityToken: "0fa0"), .init(activityToken: "10"), .init(apnsToken: "10")])
    }

    @Test func apnsTokenIsSentAgainAfterReturningToTheForeground() async {
        // the bridge may have dropped it meanwhile (Apple rejected it, the NAS was reset):
        // each return to the foreground hands it over again; other kinds stay deduped
        let api = FakeBridge(); let s = PushTokenSync(api: api)
        await s.apnsToken(Data([0xAB])); await s.activityToken(Data([0x0F]))
        await s.enteredForeground()
        await s.apnsToken(Data([0xAB])); await s.activityToken(Data([0x0F]))
        #expect(api.pushUpdates == [.init(apnsToken: "ab"), .init(activityToken: "0f"), .init(apnsToken: "ab")])
    }

    @Test(arguments: [ClientError.unauthorized, .unreachable("offline")])
    func failedSendIsRetried(_ error: ClientError) async {
        let api = FakeBridge(); let s = PushTokenSync(api: api)
        api.failNext("updatePush", error)
        await s.pushToStartToken(Data([0xEE]))   // fails: not marked as sent
        await s.pushToStartToken(Data([0xEE]))   // so the same token goes out again
        await s.pushToStartToken(Data([0xEE]))   // now it was accepted: not resent
        #expect(api.pushUpdates == [.init(pushToStartToken: "ee"), .init(pushToStartToken: "ee")])
    }

    @Test func newerTokenWinsOverAnOlderSendStillInFlight() async throws {
        let api = FakeBridge(); let s = PushTokenSync(api: api)
        api.hang("updatePush")
        let first = Task { await s.activityToken(Data([0xAA])) }
        // wait until token A has reached the bridge and hangs there
        while api.pushUpdates.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        let second = Task { await s.activityToken(Data([0xBB])) }
        let duplicate = Task { await s.activityToken(Data([0xBB])) }   // concurrent identical token
        try await Task.sleep(for: .milliseconds(20))
        #expect(api.pushUpdates == [.init(activityToken: "aa")])   // B waits for A: the bridge sees them in order
        api.hang("updatePush", false)
        await first.value; await second.value; await duplicate.value
        #expect(api.pushUpdates == [.init(activityToken: "aa"), .init(activityToken: "bb")])
        // B is the accepted token, A is not
        await s.activityToken(Data([0xBB]))
        #expect(api.pushUpdates.count == 2)
        await s.activityToken(Data([0xAA]))
        #expect(api.pushUpdates == [.init(activityToken: "aa"), .init(activityToken: "bb"), .init(activityToken: "aa")])
    }

    @Test func supersededQueuedTokenIsNotSent() async throws {
        let api = FakeBridge(); let s = PushTokenSync(api: api)
        api.hang("updatePush")
        let first = Task { await s.pushToStartToken(Data([0x01])) }
        while api.pushUpdates.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        let second = Task { await s.pushToStartToken(Data([0x02])) }
        try await Task.sleep(for: .milliseconds(10))
        let third = Task { await s.pushToStartToken(Data([0x03])) }
        try await Task.sleep(for: .milliseconds(10))
        api.hang("updatePush", false)
        await first.value; await second.value; await third.value
        // 02 was replaced by 03 before its turn came: only the newest goes out after 01
        #expect(api.pushUpdates == [.init(pushToStartToken: "01"), .init(pushToStartToken: "03")])
    }
}
