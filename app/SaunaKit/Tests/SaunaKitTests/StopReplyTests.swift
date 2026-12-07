import Foundation
import Testing
@testable import SaunaKit

@Suite struct StopReplyTests {
    @Test func stopAnswersTheNewStatus() async throws {
        let api = FakeBridge()
        #expect(try await api.stopIgnoringUnreadableReply() == api.status)
        #expect(api.calls == ["stop"])
    }

    @Test func unreadableReplyStillCountsAsStopped() async throws {
        let api = FakeBridge()
        api.failNext("stop", .decoding)
        #expect(try await api.stopIgnoringUnreadableReply() == nil)
    }

    @Test(arguments: [
        ClientError.unauthorized, .unreachable("offline"), .bridge(BridgeError(code: "x", detail: "kaputt")),
    ])
    func otherFailuresAreReported(_ failure: ClientError) async {
        let api = FakeBridge()
        api.failNext("stop", failure)
        await #expect(throws: failure) { try await api.stopIgnoringUnreadableReply() }
    }
}
