import Foundation

/// What a home or lock screen widget shows, derived from the last status and whether the device is paired.
public indirect enum WidgetEntryState: Equatable, Sendable {
    case notPaired
    case noData
    case off(temp: Int?, target: Int, mode: Mode)
    case running(temp: Int?, target: Int, mode: Mode, fraction: Double, readiness: String?, curve: [Int])
    /// The base state (off or running) from data older than `staleAfter`, or while the bridge cannot
    /// reach Klafs (it then keeps serving its last status). `asOf` is the age of the data.
    case stale(base: WidgetEntryState, asOf: Date)

    public static let staleAfter: TimeInterval = 10 * 60

    public static func make(
        status: StatusDTO?, savedAt: Date?, hasToken: Bool, now: Date, curve: [Int] = []
    ) -> WidgetEntryState {
        guard hasToken else { return .notPaired }
        guard let status else { return .noData }
        let presenter = StatusPresenter(status: status, now: now)
        let base: WidgetEntryState
        switch status.state {
        case .heating, .ready:
            base = .running(
                temp: status.currentTemperature, target: status.targetTemperature, mode: status.mode,
                fraction: presenter.ringFraction, readiness: presenter.readinessLine, curve: curve)
        case .off, .scheduled, .offline:
            base = .off(temp: status.currentTemperature, target: status.targetTemperature, mode: status.mode)
        }
        let asOf = dataAge(status: status, savedAt: savedAt)
        if status.bridgeStatus != "ok" {
            return .stale(base: base, asOf: asOf ?? now)
        }
        if let asOf, now.timeIntervalSince(asOf) > staleAfter {
            return .stale(base: base, asOf: asOf)
        }
        return base
    }

    /// The older of when the snapshot was saved and when the bridge last heard from Klafs: a fresh save
    /// of old bridge data is still old.
    static func dataAge(status: StatusDTO, savedAt: Date?) -> Date? {
        [savedAt, status.updatedAt].compactMap { $0 }.min()
    }

    /// "Stand HH:MM" for stale entries, nil otherwise.
    public var staleLine: String? {
        guard case let .stale(_, asOf) = self else { return nil }
        return "Stand " + Formatters.clock(asOf, timeZone: TimeZone(identifier: "Europe/Berlin")!)
    }

    /// The entry without the stale wrapper.
    public var base: WidgetEntryState {
        if case let .stale(base, _) = self { return base }
        return self
    }

    public var mode: Mode? {
        switch base {
        case let .off(_, _, mode), let .running(_, _, mode, _, _, _): mode
        default: nil
        }
    }
}
