import SaunaKit
import WidgetKit

struct SaunaEntry: TimelineEntry {
    let date: Date
    let state: WidgetEntryState
}

extension SaunaEntry {
    static let sampleRunning = SaunaEntry(
        date: .now,
        state: .running(temp: 62, target: 80, mode: .sauna, fraction: 0.74, readiness: "bereit ca. 18:42",
                        curve: [24, 31, 38, 45, 51, 56, 59, 62]))
    static let sampleOff = SaunaEntry(date: .now, state: .off(temp: 21, target: 80, mode: .sauna))
    static let sampleStale = SaunaEntry(
        date: .now, state: .stale(base: sampleRunning.state, asOf: .now.addingTimeInterval(-15 * 60)))
    static let sampleNotPaired = SaunaEntry(date: .now, state: .notPaired)
    static let sampleNoData = SaunaEntry(date: .now, state: .noData)
}

/// Builds the timeline from `WidgetTimeline` (live status with 10 s timeout, App Group snapshot as fallback,
/// "Nicht gekoppelt" when the bridge rejects the token, a stale entry once the data is 10 minutes old).
struct StatusProvider: TimelineProvider {
    private let snapshots = AppGroupSnapshotStore()

    func placeholder(in context: Context) -> SaunaEntry { .sampleRunning }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (SaunaEntry) -> Void) {
        if context.isPreview {
            let snapshot = snapshots.load()
            let state = WidgetEntryState.make(
                status: snapshot?.status, savedAt: snapshot?.savedAt, hasToken: true, now: .now)
            completion(SaunaEntry(date: .now, state: state))
            return
        }
        let snapshots = snapshots
        Task {
            let entries = await WidgetTimeline.load(api: BridgeSession.pairedClient(), snapshots: snapshots, now: .now)
            completion(entries.first.map(SaunaEntry.init) ?? SaunaEntry(date: .now, state: .noData))
        }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<SaunaEntry>) -> Void) {
        let snapshots = snapshots
        Task {
            let entries = await WidgetTimeline.load(api: BridgeSession.pairedClient(), snapshots: snapshots, now: .now)
            completion(Timeline(entries: entries.map(SaunaEntry.init), policy: .after(WidgetTimeline.nextReload(entries))))
        }
    }
}

extension SaunaEntry {
    init(_ entry: WidgetTimelineEntry) {
        self.init(date: entry.date, state: entry.state)
    }
}
