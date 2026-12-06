import Foundation
@testable import SaunaKit

let berlin = TimeZone(identifier: "Europe/Berlin")!

/// Berlin wall-clock date on 2026-12-06 (CET, UTC+1).
func berlinDate(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = berlin
    return cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: hour, minute: minute, second: second))!
}

/// Decodes a status fixture so tests can mutate individual fields.
func statusFixture(_ name: String = "status_heating") throws -> StatusDTO {
    try JSONDecoder.bridge.decode(StatusDTO.self, from: fixture(name))
}
