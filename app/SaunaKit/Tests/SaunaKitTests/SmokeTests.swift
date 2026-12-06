import Testing
@testable import SaunaKit

@Test func constantsMatchBridge() {
    #expect(SaunaConfig.apiBase.absoluteString == "https://sauna.jb23.myds.me/api/v1")
    #expect(SaunaConfig.relyingParty == "sauna.jb23.myds.me")
}
