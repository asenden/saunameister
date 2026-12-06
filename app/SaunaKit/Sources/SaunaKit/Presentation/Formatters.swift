import Foundation

/// Shared German time formatting for status texts (24-hour, explicit time zone).
enum Formatters {
    static let locale = Locale(identifier: "de_DE")

    /// "HH:mm" in the given time zone.
    static func clock(_ date: Date, timeZone: TimeZone) -> String {
        date.formatted(
            Date.FormatStyle(locale: locale, timeZone: timeZone)
                .hour(.twoDigits(amPM: .omitted))
                .minute(.twoDigits)
        )
    }

    /// "H:MM h", e.g. 135 → "2:15 h".
    static func duration(minutes: Int) -> String {
        let m = max(0, minutes)
        return "\(m / 60):" + String(format: "%02d", m % 60) + " h"
    }
}
