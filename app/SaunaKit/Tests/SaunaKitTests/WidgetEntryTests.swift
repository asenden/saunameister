import Foundation
import Testing
@testable import SaunaKit

@Suite struct WidgetEntryTests {
    let now = berlinDate(17, 58)

    @Test func widgetEntryWithoutTokenSaysNotPaired() throws {
        let status = try statusFixture()
        #expect(WidgetEntryState.make(status: status, savedAt: now, hasToken: false, now: now) == .notPaired)
        #expect(WidgetEntryState.make(status: nil, savedAt: nil, hasToken: false, now: now) == .notPaired)
    }

    @Test func noSnapshotIsNoData() {
        #expect(WidgetEntryState.make(status: nil, savedAt: nil, hasToken: true, now: now) == .noData)
    }

    @Test func offEntry() throws {
        var s = try statusFixture("status_off")
        s.currentTemperature = 21; s.targetTemperature = 45; s.mode = .infrared
        let entry = WidgetEntryState.make(status: s, savedAt: now, hasToken: true, now: now)
        #expect(entry == .off(temp: 21, target: 45, mode: .infrared))
    }

    @Test func runningEntryHasFraction() throws {
        let s = try statusFixture()
        let entry = WidgetEntryState.make(status: s, savedAt: now, hasToken: true, now: now, curve: [50, 62])
        guard case let .running(temp, target, mode, fraction, readiness, curve) = entry else {
            Issue.record("expected running, got \(entry)"); return
        }
        #expect(temp == 62 && target == 80 && mode == .sauna)
        #expect(abs(fraction - (62.0 - 10) / (80 - 10)) < 0.0001)
        #expect(readiness == "bereit ca. 18:42")
        #expect(curve == [50, 62])
    }

    @Test func oldSnapshotIsMarkedStale() throws {
        let s = try statusFixture()
        let savedAt = now.addingTimeInterval(-11 * 60)
        let entry = WidgetEntryState.make(status: s, savedAt: savedAt, hasToken: true, now: now)
        guard case let .stale(base, at) = entry else { Issue.record("expected stale, got \(entry)"); return }
        #expect(at == savedAt)
        if case .running = base {} else { Issue.record("base should be running") }
        #expect(entry.staleLine == "Stand 17:47")
    }

    @Test func freshLiveStatusIsNotStale() throws {
        let s = try statusFixture()
        let entry = WidgetEntryState.make(status: s, savedAt: now.addingTimeInterval(-9 * 60), hasToken: true, now: now)
        if case .stale = entry { Issue.record("must not be stale") }
        #expect(entry.staleLine == nil)
    }

    @Test func freshSaveOfOldBridgeDataIsStale() throws {
        // The bridge keeps serving its last status while Klafs is unreachable: savedAt is fresh, updated_at is not.
        var s = try statusFixture()
        s.updatedAt = now.addingTimeInterval(-11 * 60)
        let entry = WidgetEntryState.make(status: s, savedAt: now, hasToken: true, now: now)
        guard case let .stale(base, asOf) = entry else { Issue.record("expected stale, got \(entry)"); return }
        #expect(asOf == s.updatedAt)
        if case .running = base {} else { Issue.record("base should be running") }
        #expect(entry.staleLine == "Stand 17:47")
    }

    @Test(arguments: ["klafs_unreachable", "klafs_login_failed", "klafs_account_locked"])
    func bridgeTroubleIsStaleEvenWhenRecent(_ bridgeStatus: String) throws {
        var s = try statusFixture()
        s.bridgeStatus = bridgeStatus
        let entry = WidgetEntryState.make(status: s, savedAt: now, hasToken: true, now: now)
        guard case let .stale(_, asOf) = entry else { Issue.record("expected stale, got \(entry)"); return }
        #expect(asOf == s.updatedAt)   // 17:56:10 is older than savedAt
        #expect(entry.staleLine == "Stand 17:56")
    }

    @Test func scheduledCountsAsOff() throws {
        var s = try statusFixture()
        s.state = .scheduled; s.scheduledStart = "18:30"
        let entry = WidgetEntryState.make(status: s, savedAt: now, hasToken: true, now: now)
        #expect(entry == .off(temp: 62, target: 80, mode: .sauna))
    }
}
