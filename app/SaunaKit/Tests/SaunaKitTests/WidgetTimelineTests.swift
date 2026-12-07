import Foundation
import Testing
@testable import SaunaKit

@Suite struct WidgetTimelineTests {
    let now = berlinDate(17, 58)

    // MARK: entries

    @Test func freshEntryTurnsStaleTenMinutesAfterItsData() throws {
        let s = try statusFixture()   // updated_at 17:56:10
        let entries = WidgetTimeline.entries(status: s, savedAt: now, hasToken: true, now: now)
        #expect(entries.count == 2)
        let first = try #require(entries.first)
        #expect(first.date == now)
        if case .running = first.state {} else { Issue.record("expected running, got \(first.state)") }
        let asOf = try #require(s.updatedAt)
        #expect(entries[1] == WidgetTimelineEntry(
            date: asOf.addingTimeInterval(WidgetEntryState.staleAfter),
            state: .stale(base: first.state, asOf: asOf)))
    }

    @Test func offEntryAlsoGetsAStaleSuccessor() throws {
        let s = try statusFixture("status_off")   // updated_at later than now: savedAt is the reference
        let entries = WidgetTimeline.entries(status: s, savedAt: now, hasToken: true, now: now)
        #expect(entries.map(\.date) == [now, now.addingTimeInterval(WidgetEntryState.staleAfter)])
        #expect(entries.last?.state == .stale(base: entries[0].state, asOf: now))
    }

    @Test func staleEntryStandsAlone() throws {
        let s = try statusFixture()
        let entries = WidgetTimeline.entries(
            status: s, savedAt: now.addingTimeInterval(-20 * 60), hasToken: true, now: now)
        #expect(entries.count == 1)
        if case .stale = entries[0].state {} else { Issue.record("expected stale, got \(entries[0].state)") }
    }

    @Test func notPairedAndNoDataStandAlone() throws {
        #expect(WidgetTimeline.entries(status: nil, savedAt: nil, hasToken: false, now: now)
            == [WidgetTimelineEntry(date: now, state: .notPaired)])
        #expect(WidgetTimeline.entries(status: nil, savedAt: nil, hasToken: true, now: now)
            == [WidgetTimelineEntry(date: now, state: .noData)])
    }

    @Test func runningReloadsAfterFiveMinutesOtherwiseFifteen() throws {
        let running = WidgetTimeline.entries(status: try statusFixture(), savedAt: now, hasToken: true, now: now)
        #expect(WidgetTimeline.nextReload(running) == now.addingTimeInterval(5 * 60))
        let off = WidgetTimeline.entries(status: try statusFixture("status_off"), savedAt: now, hasToken: true, now: now)
        #expect(WidgetTimeline.nextReload(off) == now.addingTimeInterval(15 * 60))
        let notPaired = WidgetTimeline.entries(status: nil, savedAt: nil, hasToken: false, now: now)
        #expect(WidgetTimeline.nextReload(notPaired) == now.addingTimeInterval(15 * 60))
    }

    // MARK: load

    @Test func withoutClientItIsNotPaired() async {
        let entries = await WidgetTimeline.load(api: nil, snapshots: InMemorySnapshotStore(), now: now)
        #expect(entries == [WidgetTimelineEntry(date: now, state: .notPaired)])
    }

    @Test func revokedTokenSaysNotPairedEvenWithASnapshot() async throws {
        let api = FakeBridge(status: try statusFixture())
        api.failNext("status", .unauthorized)
        let snapshots = InMemorySnapshotStore(Snapshot(status: try statusFixture(), savedAt: now))
        let entries = await WidgetTimeline.load(api: api, snapshots: snapshots, now: now)
        #expect(entries == [WidgetTimelineEntry(date: now, state: .notPaired)])
        #expect(snapshots.load()?.savedAt == now)   // snapshot left alone
    }

    @Test func liveStatusIsSavedAndBringsTheCurve() async throws {
        let s = try statusFixture()
        let api = FakeBridge(status: s)
        let detail = try JSONDecoder.bridge.decode(SessionDetail.self, from: fixture("session_detail"))
        api.sessionDetails[s.session!.id] = detail
        let snapshots = InMemorySnapshotStore()
        let entries = await WidgetTimeline.load(api: api, snapshots: snapshots, now: now)
        #expect(snapshots.load() == Snapshot(status: s, savedAt: now))
        guard case let .running(_, _, _, _, _, curve) = entries.first?.state else {
            Issue.record("expected running, got \(String(describing: entries.first))"); return
        }
        #expect(curve == Array(detail.points.compactMap(\.temperature).suffix(30)))
        #expect(!curve.isEmpty)
    }

    @Test func unreachableBridgeFallsBackToTheSnapshot() async throws {
        let api = FakeBridge(status: try statusFixture())
        api.failNext("status", .unreachable("offline"))
        let savedAt = now.addingTimeInterval(-30 * 60)
        let snapshots = InMemorySnapshotStore(Snapshot(status: try statusFixture(), savedAt: savedAt))
        let entries = await WidgetTimeline.load(api: api, snapshots: snapshots, now: now)
        guard case let .stale(_, asOf) = entries.first?.state else {
            Issue.record("expected stale, got \(String(describing: entries.first))"); return
        }
        #expect(asOf == savedAt)
        #expect(snapshots.load()?.savedAt == savedAt)
    }

    @Test func slowBridgeFallsBackToTheSnapshot() async throws {
        let api = FakeBridge(status: try statusFixture())
        api.hang("status")
        let snapshots = InMemorySnapshotStore(Snapshot(status: try statusFixture("status_off"), savedAt: now))
        let entries = await WidgetTimeline.load(api: api, snapshots: snapshots, now: now, timeout: .milliseconds(20))
        #expect(api.calls == ["status"])
        if case .off = entries.first?.state.base {} else {
            Issue.record("expected the snapshot's off state, got \(String(describing: entries.first))")
        }
    }
}
