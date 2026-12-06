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

    @Test(arguments: [ClientError.unauthorized, .unreachable("offline")])
    func failedSendIsRetried(_ error: ClientError) async {
        let api = FakeBridge(); let s = PushTokenSync(api: api)
        api.failNext("updatePush", error)
        await s.pushToStartToken(Data([0xEE]))   // fails: not marked as sent
        await s.pushToStartToken(Data([0xEE]))   // so the same token goes out again
        await s.pushToStartToken(Data([0xEE]))   // now it was accepted: not resent
        #expect(api.pushUpdates == [.init(pushToStartToken: "ee"), .init(pushToStartToken: "ee")])
    }
}
