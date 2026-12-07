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
        date: .now, state: .stale(base: sampleRunning.state, savedAt: .now.addingTimeInterval(-15 * 60)))
    static let sampleNotPaired = SaunaEntry(date: .now, state: .notPaired)
    static let sampleNoData = SaunaEntry(date: .now, state: .noData)
}

/// Fetches the live status (10 s timeout), falls back to the App Group snapshot, and builds one entry.
struct StatusProvider: TimelineProvider {
    private let snapshots = AppGroupSnapshotStore()

    func placeholder(in context: Context) -> SaunaEntry { .sampleRunning }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (SaunaEntry) -> Void) {
        if context.isPreview {
            let entry = SaunaEntry(date: .now, state: Self.state(from: snapshots.load(), hasToken: true, now: .now))
            completion(entry)
            return
        }
        Task { completion(await Self.entry(snapshots: snapshots).0) }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<SaunaEntry>) -> Void) {
        Task {
            let (entry, running) = await Self.entry(snapshots: snapshots)
            let next = entry.date.addingTimeInterval(running ? 5 * 60 : 15 * 60)
            completion(Timeline(entries: [entry], policy: .after(next)))
        }
    }

    private static func state(from snapshot: Snapshot?, hasToken: Bool, now: Date) -> WidgetEntryState {
        .make(status: snapshot?.status, savedAt: snapshot?.savedAt, hasToken: hasToken, now: now)
    }

    /// The entry and whether the sauna is running (decides the refresh interval).
    private static func entry(snapshots: AppGroupSnapshotStore) async -> (SaunaEntry, Bool) {
        let now = Date()
        guard let client = BridgeSession.pairedClient() else {
            return (SaunaEntry(date: now, state: .notPaired), false)
        }
        var status: StatusDTO?
        var savedAt: Date?
        if let live = await withTimeout(seconds: 10, { try? await client.status() }) {
            status = live
            savedAt = now
            snapshots.save(live, at: now)
        } else if let snapshot = snapshots.load() {
            status = snapshot.status
            savedAt = snapshot.savedAt
        }
        var curve: [Int] = []
        if let status, status.state == .heating || status.state == .ready, let id = status.session?.id,
           let detail = await withTimeout(seconds: 10, { try? await client.session(id: id) }) {
            curve = Array(detail.points.compactMap(\.temperature).suffix(30))
        }
        let state = WidgetEntryState.make(status: status, savedAt: savedAt, hasToken: true, now: now, curve: curve)
        if case .running = state.base { return (SaunaEntry(date: now, state: state), true) }
        return (SaunaEntry(date: now, state: state), false)
    }
}

/// Runs `operation` against a timer; nil when the timer wins.
private func withTimeout<T: Sendable>(seconds: Double, _ operation: @escaping @Sendable () async -> T?) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        group.addTask { await operation() }
        group.addTask {
            try? await Task.sleep(for: .seconds(seconds))
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}
