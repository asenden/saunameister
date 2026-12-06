import Foundation

/// Pure mapping from a `StatusDTO` to the German display texts of the app.
public struct StatusPresenter: Sendable {
    public let status: StatusDTO
    public let now: Date
    public let timeZone: TimeZone

    public init(status: StatusDTO, now: Date, timeZone: TimeZone = .init(identifier: "Europe/Berlin")!) {
        self.status = status
        self.now = now
        self.timeZone = timeZone
    }

    public var chip: String {
        switch status.state {
        case .off: status.connected ? "Aus · online" : "Aus · offline"
        case .heating: "Heizt auf"
        case .ready: "Bereit"
        case .offline: "Offline"
        case .scheduled: status.scheduledStart.map { "Vorwahl \($0)" } ?? "Vorwahl"
        }
    }

    public var readinessLine: String? {
        switch status.state {
        case .heating:
            guard let forecast = status.forecastReadyAt else { return nil }
            return "bereit ca. " + Formatters.clock(forecast, timeZone: timeZone)
        case .ready:
            guard let readyAt = status.session?.readyAt else { return nil }
            let minutes = max(0, Int(now.timeIntervalSince(readyAt) / 60))
            return minutes >= 60
                ? "✓ seit \(Formatters.duration(minutes: minutes)) bereit"
                : "✓ seit \(minutes) min bereit"
        default:
            return nil
        }
    }

    public var staleLine: String? {
        guard let updatedAt = status.updatedAt, now.timeIntervalSince(updatedAt) > 120 else { return nil }
        return "Stand " + Formatters.clock(updatedAt, timeZone: timeZone)
    }

    public var bridgeBanner: String? {
        switch status.bridgeStatus {
        case "klafs_login_failed": "Klafs-Anmeldung fehlgeschlagen – Zugangsdaten des Dienstes prüfen."
        case "klafs_account_locked": "Klafs-Konto gesperrt – in der Klafs-App entsperren."
        case "klafs_unreachable": "Klafs nicht erreichbar – Werte evtl. veraltet."
        default: nil
        }
    }

    public var ringFraction: Double {
        guard let current = status.currentTemperature else { return 0 }
        let lower = status.mode.temperatureRange.lowerBound
        let target = status.targetTemperature
        guard target > lower else { return current >= target ? 1 : 0 }
        return min(1, max(0, Double(current - lower) / Double(target - lower)))
    }

    public var targetLine: String {
        var line = "Ziel \(status.targetTemperature)°"
        if status.mode == .sanarium, let humidity = status.currentHumidity {
            line += " · 💧 \(humidity) %"
        }
        return line
    }

    public var remainingLine: String? {
        status.remainingMinutes.map { "Restzeit " + Formatters.duration(minutes: $0) }
    }

    public static func liveLines(
        _ c: SaunaActivityContent, now: Date,
        tz: TimeZone = .init(identifier: "Europe/Berlin")!
    ) -> (title: String, detail: String?) {
        let suffix = switch c.state {
        case .heating: "heizt auf"
        case .ready: "bereit"
        case .off: "aus"
        case .scheduled: "Vorwahl"
        case .offline: "offline"
        }
        let detail: String? = switch c.state {
        case .heating:
            c.forecastReadyAt.map {
                "bereit ca. " + Formatters.clock(Date(timeIntervalSince1970: TimeInterval($0)), timeZone: tz)
            }
        case .ready:
            c.remainingMinutes.map { "Restzeit " + Formatters.duration(minutes: $0) }
        default:
            nil
        }
        return ("\(c.mode.displayName) · \(suffix)", detail)
    }
}
