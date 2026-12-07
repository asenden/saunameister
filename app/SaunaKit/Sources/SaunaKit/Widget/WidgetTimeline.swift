import Foundation

/// One entry of a widget timeline.
public struct WidgetTimelineEntry: Equatable, Sendable {
    public let date: Date
    public let state: WidgetEntryState

    public init(date: Date, state: WidgetEntryState) {
        self.date = date
        self.state = state
    }
}

/// Builds the widgets' timeline: live status (with timeout), App Group snapshot as fallback, and a
/// second entry that marks the data stale once it is older than `WidgetEntryState.staleAfter`
/// (in case the next reload is late or fails).
public enum WidgetTimeline {
    /// The entry for `now`; fresh off/running entries get a stale successor at data age + `staleAfter`.
    public static func entries(
        status: StatusDTO?, savedAt: Date?, hasToken: Bool, now: Date, curve: [Int] = []
    ) -> [WidgetTimelineEntry] {
        let state = WidgetEntryState.make(status: status, savedAt: savedAt, hasToken: hasToken, now: now, curve: curve)
        let first = WidgetTimelineEntry(date: now, state: state)
        guard let status, let asOf = WidgetEntryState.dataAge(status: status, savedAt: savedAt) else { return [first] }
        switch state {
        case .off, .running:
            let staleAt = max(now, asOf.addingTimeInterval(WidgetEntryState.staleAfter))
            return [first, WidgetTimelineEntry(date: staleAt, state: .stale(base: state, asOf: asOf))]
        case .notPaired, .noData, .stale:
            return [first]
        }
    }

    /// Next reload: after 5 minutes while the sauna runs, otherwise after 15.
    public static func nextReload(_ entries: [WidgetTimelineEntry]) -> Date {
        guard let first = entries.first else { return Date().addingTimeInterval(15 * 60) }
        if case .running = first.state.base { return first.date.addingTimeInterval(5 * 60) }
        return first.date.addingTimeInterval(15 * 60)
    }

    /// Fetches the live status (saving it as the new snapshot), falls back to the snapshot when the
    /// bridge is slow or unreachable, and says "not paired" when there is no client or the bridge no
    /// longer accepts the token. The stored credentials are left alone (the app clears them).
    public static func load(
        api: (any BridgeAPI)?, snapshots: any SnapshotStore, now: Date, timeout: Duration = .seconds(10)
    ) async -> [WidgetTimelineEntry] {
        guard let api else { return entries(status: nil, savedAt: nil, hasToken: false, now: now) }
        var status: StatusDTO?
        var savedAt: Date?
        do {
            if let live = try await withTimeout(timeout, { try await api.status() }) {
                status = live
                savedAt = now
                snapshots.save(live, at: now)
            }
        } catch ClientError.unauthorized {
            return entries(status: nil, savedAt: nil, hasToken: false, now: now)
        } catch {
            // unreachable or unreadable: the snapshot below
        }
        if status == nil, let snapshot = snapshots.load() {
            status = snapshot.status
            savedAt = snapshot.savedAt
        }
        var curve: [Int] = []
        if let status, status.state == .heating || status.state == .ready, let id = status.session?.id,
           let detail = try? await withTimeout(timeout, { try await api.session(id: id) }) {
            curve = Array(detail.points.compactMap(\.temperature).suffix(30))
        }
        return entries(status: status, savedAt: savedAt, hasToken: true, now: now, curve: curve)
    }
}

/// Runs `operation` against a timer: its result, nil when the timer wins; errors are passed on.
func withTimeout<T: Sendable>(
    _ timeout: Duration, _ operation: @escaping @Sendable () async throws -> T
) async throws -> T? {
    try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        defer { group.cancelAll() }
        return try await group.next() ?? nil
    }
}
