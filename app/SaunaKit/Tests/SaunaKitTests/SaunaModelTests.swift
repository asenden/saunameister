import Foundation
import Synchronization
import Testing
@testable import SaunaKit

private let creds = Credentials(deviceID: 1, token: "t", host: "h")

@MainActor
private struct Rig {
    let api: FakeBridge
    let credentials = InMemoryCredentialStore(creds)
    let snapshots = InMemorySnapshotStore()
    let model: SaunaModel

    init(_ api: FakeBridge = FakeBridge(), sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in }) {
        self.api = api
        model = SaunaModel(
            api: api, credentials: credentials, snapshots: snapshots,
            clock: { Date(timeIntervalSince1970: 1_000) }, sleep: sleep)
    }
}

private func saunaStatus(_ state: SaunaState = .off) throws -> StatusDTO {
    var s = try statusFixture("status_off")
    s.mode = .sauna
    s.state = state
    return s
}

private func waitUntil(_ condition: @Sendable () -> Bool) async {
    for _ in 0..<2000 where !condition() { await Task.yield() }
}

@MainActor @Test func stopIsNeverBlocked() async throws {
    let api = FakeBridge(status: try saunaStatus()); api.hangSetTemperature = true
    let rig = Rig(api); let m = rig.model
    await m.refresh()
    m.setTarget(90)
    await waitUntil { api.calls.contains("setTemperature(90)") }   // request is in flight and never returns
    await m.stop()
    #expect(api.calls.contains("stop"))
    #expect(m.pendingTarget == nil)
    api.failNext("stop", .bridge(.init(code: "start_locked", detail: "gesperrt")))
    await m.stop()
    #expect(api.calls.filter { $0 == "stop" }.count == 2)
    #expect(m.error == "gesperrt")
}

@MainActor @Test func stopCancelsPendingDebouncedTarget() async throws {
    let api = FakeBridge(status: try saunaStatus())
    let rig = Rig(api); let m = rig.model
    await m.refresh()
    m.setTarget(90)
    await m.stop()
    await m.waitForTargetSettled()
    #expect(!api.calls.contains { $0.hasPrefix("setTemperature") })
}

@MainActor @Test func stopWithUnreadableResponseRefreshes() async throws {
    let api = FakeBridge(); let rig = Rig(api)
    api.failNext("stop", .decoding)
    await rig.model.stop()
    #expect(api.calls == ["stop", "status"])
    #expect(rig.model.error == nil)
}

@MainActor @Test func targetIsDebouncedAndClamped() async throws {
    let api = FakeBridge(status: try saunaStatus())
    let rig = Rig(api); let m = rig.model
    await m.refresh()
    m.setTarget(81); m.setTarget(82); m.setTarget(101)
    #expect(m.pendingTarget == 100)
    await m.waitForTargetSettled()
    #expect(api.calls.filter { $0.hasPrefix("setTemperature") } == ["setTemperature(100)"])
    #expect(m.pendingTarget == nil)
}

@MainActor @Test func debounceWaitsEightHundredMilliseconds() async throws {
    let slept = Mutex<[Duration]>([])
    let api = FakeBridge(status: try saunaStatus())
    let rig = Rig(api, sleep: { d in slept.withLock { $0.append(d) } })
    await rig.model.refresh()
    rig.model.setTarget(70)
    await rig.model.waitForTargetSettled()
    #expect(slept.withLock { $0 } == [.milliseconds(800)])
}

@MainActor @Test func adjustTargetStepsFromPendingValueAndClampsToModeRange() async throws {
    var s = try saunaStatus(); s.mode = .sanarium; s.targets[.sanarium] = 74
    let api = FakeBridge(status: s)
    let rig = Rig(api); let m = rig.model
    await m.refresh()
    m.adjustTarget(by: 1); m.adjustTarget(by: 1); m.adjustTarget(by: 1)
    #expect(m.pendingTarget == 75)
    await m.waitForTargetSettled()
    #expect(api.calls.filter { $0.hasPrefix("setTemperature") } == ["setTemperature(75)"])
}

@MainActor @Test func networkErrorKeepsLastStatusAndFlagsIt() async throws {
    let api = FakeBridge(); let rig = Rig(api); let m = rig.model
    await m.refresh()
    let before = m.status
    #expect(before != nil)
    api.failNext("status", .unreachable("<html>502 Bad Gateway</html>"))
    await m.refresh()
    #expect(m.status == before)
    #expect(m.isStale)
    #expect(m.error == "Dienst nicht erreichbar")
    await m.refresh()
    #expect(!m.isStale)
    #expect(m.error == nil)
}

@MainActor @Test func bridgeAndDecodingErrorsAreShownInGerman() async throws {
    let api = FakeBridge(); let rig = Rig(api); let m = rig.model
    api.failNext("status", .bridge(.init(code: "x", detail: "Sauna offline")))
    await m.refresh()
    #expect(m.error == "Sauna offline")
    api.failNext("setMode", .decoding)
    await m.setMode(.sauna)
    #expect(m.error == "Unerwartete Antwort vom Dienst")
}

@MainActor @Test func unauthorizedResetsPairing() async throws {
    let api = FakeBridge(); let rig = Rig(api); let m = rig.model
    api.failNext("status", .unauthorized)
    await m.runForegroundLoop()
    #expect(m.needsPairing)
    #expect(rig.credentials.load() == nil)
    #expect(api.calls == ["status"])
    await m.refresh(); await m.stop(); await m.setMode(.sauna)
    #expect(api.calls == ["status"])
}

@MainActor @Test func foregroundLoopUsesTenSecondsWhileActiveElseThirty() async throws {
    let api = FakeBridge(status: try statusFixture("status_heating"))
    let slept = Mutex<[Duration]>([])
    let rig = Rig(api, sleep: { d in
        let n = slept.withLock { $0.append(d); return $0.count }
        if n == 1 { api.status = try statusFixture("status_off") }
        if n >= 2 { throw CancellationError() }
    })
    await rig.model.runForegroundLoop()
    #expect(slept.withLock { $0 } == [.seconds(10), .seconds(30)])
    #expect(api.calls == ["status", "status"])
}

@MainActor @Test func foregroundLoopEndsOnCancellation() async throws {
    let api = FakeBridge()
    let rig = Rig(api, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
    let model = rig.model
    let task = Task { @MainActor in await model.runForegroundLoop() }
    await waitUntil { api.calls.count == 1 }
    task.cancel()
    await task.value
    #expect(api.calls == ["status"])
}

@MainActor @Test func commandResultIsSnapshotted() async throws {
    let api = FakeBridge(); let rig = Rig(api)
    await rig.model.refresh()
    var returned = try statusFixture("status_off"); returned.light = LightState(on: true, brightness: 10)
    api.status = returned
    await rig.model.setLight(.main, on: true)
    #expect(api.calls.last == "setLight(main,on=true,brightness=10)")
    #expect(rig.snapshots.load()?.status == returned)
    #expect(rig.snapshots.load()?.savedAt == Date(timeIntervalSince1970: 1_000))
    #expect(rig.model.status == returned)
}

@MainActor @Test func brightnessAndBathingTimeCallBridge() async throws {
    let api = FakeBridge(); let rig = Rig(api)
    await rig.model.refresh()
    await rig.model.setBrightness(.sunset, 4)
    await rig.model.setBathingTime(set: true, hours: 1, minutes: 30)
    #expect(api.calls.suffix(2) == ["setLight(sunset,on=true,brightness=4)", "setBathingTime(true,1,30)"])
    await rig.model.setBrightness(.main, 99); await rig.model.setBrightness(.main, 0)
    #expect(api.calls.suffix(2) == ["setLight(main,on=false,brightness=10)", "setLight(main,on=false,brightness=1)"])
}

@MainActor @Test func levelGoesToModeSpecificEndpoint() async throws {
    let api = FakeBridge(); let rig = Rig(api); let m = rig.model

    var s = try statusFixture("status_off"); s.mode = .sanarium; api.status = s
    await m.refresh(); await m.setLevel(5)
    s.mode = .infrared; api.status = s
    await m.refresh(); await m.setLevel(5)
    s.mode = .sauna; api.status = s
    await m.refresh()
    let before = api.calls.count
    await m.setLevel(5)
    #expect(api.calls.filter { $0 != "status" } == ["setHumidity(5)", "setIRLevel(5)"])
    #expect(api.calls.count == before)

    s.mode = .sanarium; api.status = s
    await m.refresh(); await m.setLevel(99); await m.setLevel(0)
    #expect(api.calls.suffix(2) == ["setHumidity(10)", "setHumidity(1)"])
}

@MainActor @Test func snapshotStoresRoundTrip() throws {
    let store = InMemorySnapshotStore()
    #expect(store.load() == nil)
    let s = try statusFixture()
    store.save(s, at: Date(timeIntervalSince1970: 5))
    #expect(store.load() == Snapshot(status: s, savedAt: Date(timeIntervalSince1970: 5)))
    // No App Group in a test process: loading fails soft, saving is a no-op.
    #expect(AppGroupSnapshotStore(appGroup: "group.invalid.test").load() == nil)
    AppGroupSnapshotStore(appGroup: "group.invalid.test").save(s, at: Date())
}

@MainActor @Test func stalePollDoesNotOverwriteStopResult() async throws {
    var heating = try statusFixture("status_heating"); heating.mode = .sauna
    let api = FakeBridge(status: heating)
    let rig = Rig(api); let m = rig.model
    await m.refresh()
    api.hang("status")
    let model = m
    let poll = Task { @MainActor in await model.refresh() }
    await waitUntil { api.calls.filter { $0 == "status" }.count == 2 }   // poll in flight, will answer "heating"
    var off = heating; off.state = .off
    api.status = off
    await m.stop()
    #expect(m.status == off)
    rig.snapshots.save(off, at: Date(timeIntervalSince1970: 7))
    api.hang("status", false)                                             // old poll answer lands now
    await poll.value
    #expect(m.status == off)
    #expect(rig.snapshots.load()?.savedAt == Date(timeIntervalSince1970: 7))   // not re-snapshotted
}

@MainActor @Test func acceptTakesStatusFromStartOrProgram() async throws {
    let api = FakeBridge(status: try saunaStatus())
    let rig = Rig(api); let m = rig.model
    await m.refresh()
    api.failNext("status", .unreachable("down"))
    await m.refresh()
    m.setTarget(90)
    #expect(m.isStale && m.error != nil && m.pendingTarget == 90)
    let started = try statusFixture("status_heating")
    m.accept(started)
    #expect(m.status == started)
    #expect(!m.isStale)
    #expect(m.error == nil)
    #expect(m.pendingTarget == nil)
    #expect(rig.snapshots.load() == Snapshot(status: started, savedAt: Date(timeIntervalSince1970: 1_000)))
    await m.waitForTargetSettled()
    #expect(!api.calls.contains { $0.hasPrefix("setTemperature") })   // the accepted status wins
}

@MainActor @Test func acceptDiscardsPollThatBeganEarlier() async throws {
    let api = FakeBridge(status: try saunaStatus())
    let rig = Rig(api); let m = rig.model
    api.hang("status")
    let model = m
    let poll = Task { @MainActor in await model.refresh() }
    await waitUntil { api.calls == ["status"] }   // poll in flight, will answer "off"
    let started = try statusFixture("status_heating")
    m.accept(started)
    api.hang("status", false)
    await poll.value
    #expect(m.status == started)
}

@MainActor @Test func initShowsSavedSnapshotAsStaleUntilFirstRefresh() async throws {
    let saved = try statusFixture("status_heating")
    let snapshots = InMemorySnapshotStore(Snapshot(status: saved, savedAt: Date(timeIntervalSince1970: 5)))
    let api = FakeBridge(status: try saunaStatus())
    let m = SaunaModel(api: api, credentials: InMemoryCredentialStore(creds), snapshots: snapshots,
                       clock: { Date(timeIntervalSince1970: 1_000) }, sleep: { _ in })
    #expect(m.status == saved)
    #expect(m.isStale)
    #expect(m.error == nil)
    #expect(api.calls.isEmpty)
    await m.refresh()
    #expect(m.status == api.status)
    #expect(!m.isStale)
}

@MainActor @Test func cancelledRequestShowsNoErrorAndKeepsStaleness() async throws {
    let api = BridgeClient(token: { "t" }, transport: StubTransport(error: URLError(.cancelled)))
    let fresh = SaunaModel(api: api, credentials: InMemoryCredentialStore(creds), snapshots: InMemorySnapshotStore())
    await fresh.refresh()
    await fresh.stop()
    #expect(fresh.error == nil)
    #expect(!fresh.isStale)

    let saved = InMemorySnapshotStore(Snapshot(status: try statusFixture(), savedAt: Date(timeIntervalSince1970: 5)))
    let preloaded = SaunaModel(api: api, credentials: InMemoryCredentialStore(creds), snapshots: saved)
    await preloaded.refresh()
    #expect(preloaded.error == nil)
    #expect(preloaded.isStale)
}

@MainActor @Test func rejectedCommandWhileOfflineSaysWhy() async throws {
    let api = FakeBridge(status: try saunaStatus(.offline)); let rig = Rig(api); let m = rig.model
    await m.refresh()
    api.failNext("stop", .bridge(.init(code: "klafs_rejected", detail: "Klafs hat den Befehl abgelehnt: Gerät/Sauna nicht verbunden")))
    await m.stop()
    #expect(m.error == SaunaModel.offlineRejection)
    // online, Klafs' own reason stays
    api.status = try saunaStatus(.heating)
    await m.refresh()
    api.failNext("stop", .bridge(.init(code: "klafs_rejected", detail: "Klafs hat den Befehl abgelehnt: Tür offen")))
    await m.stop()
    #expect(m.error == "Klafs hat den Befehl abgelehnt: Tür offen")
}
