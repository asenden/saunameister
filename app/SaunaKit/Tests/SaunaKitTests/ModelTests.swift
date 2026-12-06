import Foundation
import Testing
@testable import SaunaKit

@Test func decodesRealOffStatus() throws {
    let s = try JSONDecoder.bridge.decode(StatusDTO.self, from: fixture("status_off"))
    #expect(s.mode == .infrared && s.state == .off && s.currentTemperature == nil)
    #expect(s.targets[.sauna] == 60 && s.sunset.on && s.bathingTime.minutes == 30)
}

@Test func decodesHeatingWithForecast() throws {
    let s = try JSONDecoder.bridge.decode(StatusDTO.self, from: fixture("status_heating"))
    #expect(s.forecastReadyAt == ISO8601DateFormatter().date(from: "2026-12-06T17:42:00Z"))
    #expect(s.state == .heating && s.currentTemperature == 62 && s.session?.id == 12)
}

@Test func contentStateRoundTripsWithSnakeCaseKeys() throws {
    let c = try JSONDecoder().decode(SaunaActivityContent.self, from: fixture("content_state"))   // plain decoder, as ActivityKit uses it
    #expect(c.forecastReadyAt == 1796578920)   // 2026-12-06 18:42 Berlin
    #expect(c.recent.count == 9)
    let keys = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(c)) as? [String: Any])
    #expect(Set(keys.keys) == ["mode", "state", "current_temperature", "target_temperature", "humidity", "remaining_minutes", "forecast_ready_at", "ready_since", "recent"])
}

@Test func modeRangesMatchSpec() {
    #expect(Mode.sauna.temperatureRange == 10...100 && Mode.sanarium.temperatureRange == 40...75 && Mode.infrared.temperatureRange == 20...65)
    #expect(Mode.allCases.map(\.displayName) == ["Sauna", "Sanarium", "Infrarot"])
}

@Test func decodesBridgeError() throws {
    let e = try JSONDecoder.bridge.decode(BridgeError.self, from: fixture("error_wrong_pin"))
    #expect(e.code == "wrong_pin" && e.remainingAttempts == 4 && e.detail == "Falsche PIN. Noch 4 Versuche." && e.until == nil)
}

@Test func decodesStartLockedUntil() throws {
    let e = try JSONDecoder.bridge.decode(BridgeError.self, from: fixture("error_start_locked"))
    #expect(e.code == "start_locked" && e.until == ISO8601DateFormatter().date(from: "2026-12-06T17:15:00Z"))
}

@Test func decodesPrograms() throws {
    let ps = try JSONDecoder.bridge.decode([Program].self, from: fixture("programs"))
    #expect(ps.count == 21)
    #expect(ps.filter { $0.mode == .sauna }.count == 8 && ps.filter { $0.mode == .sanarium }.count == 8 && ps.filter { $0.mode == .infrared }.count == 5)
    for mode in Mode.allCases { #expect(ps.filter { $0.mode == mode && $0.isDefault }.count == 1) }
    #expect(Set(ps.map(\.id)).count == 21 && ps[0].id == "1a3d7528-5a50-4a18-ac68-75701052aa96")
    #expect(ps[0].name == "Finnische Sauna" && ps[0].temperature == 90 && ps[0].humLevel == 0)
}

@Test func decodesSessionDetail() throws {
    let d = try JSONDecoder.bridge.decode(SessionDetail.self, from: fixture("session_detail"))
    #expect(d.id == 12 && d.mode == .sauna && d.heatupMinutes == 48 && d.maxTemperature == 82)
    #expect(d.points.count == 4 && d.points[2].humidity == 12 && d.points[0].humidity == nil)
    #expect(d.summary.endedAt == ISO8601DateFormatter().date(from: "2026-12-06T18:20:00Z"))
}

@Test func decodesDevices() throws {
    let ds = try JSONDecoder.bridge.decode([DeviceDTO].self, from: fixture("devices"))
    #expect(ds.count == 2 && ds[0].isMe && !ds[1].isMe && ds[1].lastSeen == nil && ds[0].person == "Anna")
}
