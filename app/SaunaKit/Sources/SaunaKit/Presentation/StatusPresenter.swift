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

    /// The main button offers "Starten" only when the sauna is definitely off; in every other state
    /// (heating, ready, scheduled, offline – a disconnected module may still heat – or not loaded yet)
    /// it offers "Stoppen".
    public static func offersStart(_ state: SaunaState?) -> Bool {
        state == .off
    }

    /// Light, bathing time, levels, target and mode only reach a sauna Klafs is connected to
    /// (and one whose state is known). Stop is always offered.
    public static func acceptsCommands(_ state: SaunaState?) -> Bool {
        state != nil && state != .offline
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

    /// While off the bridge reads Klafs only every 150 s, so "Stand …" appears only after two missed
    /// reads; while active (reads every 30 s) after two minutes.
    public var staleLine: String? {
        let limit: TimeInterval = status.state == .off ? 330 : 120
        guard let updatedAt = status.updatedAt, now.timeIntervalSince(updatedAt) > limit else { return nil }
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

    /// Klafs refuses remote starts until someone checks the cabin at the panel again. Shown while a
    /// start is possible or pending; once the sauna runs, or cannot be reached at all, it does not matter.
    public var cabinCheckBanner: String? {
        guard status.cabinCheckRequired == true, status.state == .off || status.state == .scheduled else {
            return nil
        }
        return Self.cabinCheckText
    }

    public static let cabinCheckText =
        "Fernstart gesperrt: am Bedienteil „Kabinenkontrolle“ antippen, Tür öffnen und schließen."

    public var ringFraction: Double {
        Self.fraction(current: status.currentTemperature, target: status.targetTemperature, mode: status.mode)
    }

    /// Heat-up progress of the Live Activity, measured like `ringFraction`.
    public static func heatFraction(_ c: SaunaActivityContent) -> Double {
        fraction(current: c.currentTemperature, target: c.targetTemperature, mode: c.mode)
    }

    /// 0 at the mode's lowest temperature, 1 at the target.
    private static func fraction(current: Int?, target: Int, mode: Mode) -> Double {
        guard let current else { return 0 }
        let lower = mode.temperatureRange.lowerBound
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
        Self.remainingLine(minutes: status.remainingMinutes)
    }

    /// "Restzeit H:MM h", nil without a bathing time.
    public static func remainingLine(minutes: Int?) -> String? {
        minutes.map { "Restzeit " + Formatters.duration(minutes: $0) }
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
            remainingLine(minutes: c.remainingMinutes)
        default:
            nil
        }
        return ("\(c.mode.displayName) · \(suffix)", detail)
    }
}
