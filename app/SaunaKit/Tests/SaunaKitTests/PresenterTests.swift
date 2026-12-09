import Foundation
import Testing
@testable import SaunaKit

@Suite struct PresenterTests {
    let now = berlinDate(17, 54, 30)

    func presenter(_ s: StatusDTO, now: Date? = nil) -> StatusPresenter {
        StatusPresenter(status: s, now: now ?? self.now, timeZone: berlin)
    }

    @Test func startIsOfferedOnlyWhenDefinitelyOff() {
        #expect(StatusPresenter.offersStart(.off))
        // Anything else may be heating (offline: a disconnected module can still heat) or is unknown: Stop.
        for state: SaunaState? in [.heating, .ready, .scheduled, .offline, nil] {
            #expect(!StatusPresenter.offersStart(state), "state \(String(describing: state))")
        }
    }

    @Test func chipTexts() throws {
        var s = try statusFixture()
        s.state = .off; s.connected = true
        #expect(presenter(s).chip == "Aus · online")
        s.connected = false
        #expect(presenter(s).chip == "Aus · offline")
        s.state = .heating
        #expect(presenter(s).chip == "Heizt auf")
        s.state = .ready
        #expect(presenter(s).chip == "Bereit")
        s.state = .offline
        #expect(presenter(s).chip == "Offline")
    }

    @Test func scheduledChip() throws {
        var s = try statusFixture()
        s.state = .scheduled; s.scheduledStart = "18:30"
        #expect(presenter(s).chip == "Vorwahl 18:30")
        s.scheduledStart = nil
        #expect(presenter(s).chip == "Vorwahl")
    }

    @Test func heatingReadiness() throws {
        let s = try statusFixture()
        #expect(presenter(s).readinessLine == "bereit ca. 18:42")
    }

    @Test func noForecastNoTime() throws {
        var s = try statusFixture()
        s.forecastReadyAt = nil
        #expect(presenter(s).readinessLine == nil)
    }

    @Test func readySinceMinutes() throws {
        var s = try statusFixture()
        s.state = .ready
        s.session = SessionRef(id: 12, startedAt: now.addingTimeInterval(-3600), readyAt: now.addingTimeInterval(-12 * 60 - 20))
        #expect(presenter(s).readinessLine == "✓ seit 12 min bereit")
        s.session?.readyAt = now.addingTimeInterval(-75 * 60)
        #expect(presenter(s).readinessLine == "✓ seit 1:15 h bereit")
        s.session?.readyAt = now.addingTimeInterval(60)
        #expect(presenter(s).readinessLine == "✓ seit 0 min bereit")
        s.session?.readyAt = nil
        #expect(presenter(s).readinessLine == nil)
    }

    @Test func readinessNilWhenOff() throws {
        var s = try statusFixture("status_off")
        s.forecastReadyAt = berlinDate(18, 0)
        #expect(presenter(s).readinessLine == nil)
    }

    @Test func staleDataShowsTimestamp() throws {
        var s = try statusFixture()
        s.updatedAt = berlinDate(17, 52)
        #expect(presenter(s, now: berlinDate(17, 54, 30)).staleLine == "Stand 17:52")
        #expect(presenter(s, now: berlinDate(17, 53, 30)).staleLine == nil)
        s.updatedAt = nil
        #expect(presenter(s).staleLine == nil)
    }

    @Test func offStatusIsStaleOnlyAfterTwoMissedReads() throws {
        var s = try statusFixture("status_off")
        s.updatedAt = berlinDate(17, 52)
        #expect(presenter(s, now: berlinDate(17, 56)).staleLine == nil)
        #expect(presenter(s, now: berlinDate(17, 58)).staleLine == "Stand 17:52")
    }

    @Test func bridgeStatusBanner() throws {
        var s = try statusFixture()
        let expected: [(String, String?)] = [
            ("klafs_login_failed", "Klafs-Anmeldung fehlgeschlagen – Zugangsdaten des Dienstes prüfen."),
            ("klafs_account_locked", "Klafs-Konto gesperrt – in der Klafs-App entsperren."),
            ("klafs_unreachable", "Klafs nicht erreichbar – Werte evtl. veraltet."),
            ("ok", nil),
        ]
        for (code, text) in expected {
            s.bridgeStatus = code
            #expect(presenter(s).bridgeBanner == text)
        }
    }

    @Test func ringFractionClamps() throws {
        var s = try statusFixture()
        s.mode = .sauna; s.targetTemperature = 80
        s.currentTemperature = 24
        #expect(abs(presenter(s).ringFraction - 0.2) < 1e-9)
        s.currentTemperature = 95
        #expect(presenter(s).ringFraction == 1.0)
        s.currentTemperature = 5
        #expect(presenter(s).ringFraction == 0)
        s.currentTemperature = nil
        #expect(presenter(s).ringFraction == 0)
    }

    @Test func ringFractionUsesModeRangeAndGuardsDegenerateTarget() throws {
        var s = try statusFixture()
        s.mode = .sanarium; s.targetTemperature = 74; s.currentTemperature = 57
        #expect(abs(presenter(s).ringFraction - 0.5) < 1e-9)
        s.targetTemperature = 40
        s.currentTemperature = 30
        #expect(presenter(s).ringFraction == 0)
        s.currentTemperature = 41
        #expect(presenter(s).ringFraction == 1)
        s.currentTemperature = nil
        #expect(presenter(s).ringFraction == 0)
    }

    @Test func heatFractionForLiveActivity() {
        var c = SaunaActivityContent(mode: .sauna, state: .heating, currentTemperature: 24, targetTemperature: 80)
        #expect(abs(StatusPresenter.heatFraction(c) - 0.2) < 1e-9)
        c.currentTemperature = 95
        #expect(StatusPresenter.heatFraction(c) == 1)
        c.currentTemperature = nil
        #expect(StatusPresenter.heatFraction(c) == 0)
        c.mode = .sanarium; c.targetTemperature = 74; c.currentTemperature = 57
        #expect(abs(StatusPresenter.heatFraction(c) - 0.5) < 1e-9)
    }

    @Test func targetLine() throws {
        var s = try statusFixture()
        s.targetTemperature = 80; s.currentHumidity = 12
        #expect(presenter(s).targetLine == "Ziel 80°")
        s.mode = .sanarium
        #expect(presenter(s).targetLine == "Ziel 80° · 💧 12 %")
        s.currentHumidity = nil
        #expect(presenter(s).targetLine == "Ziel 80°")
    }

    @Test func remainingLine() throws {
        var s = try statusFixture()
        s.remainingMinutes = 135
        #expect(presenter(s).remainingLine == "Restzeit 2:15 h")
        s.remainingMinutes = 90
        #expect(presenter(s).remainingLine == "Restzeit 1:30 h")
        s.remainingMinutes = 5
        #expect(presenter(s).remainingLine == "Restzeit 0:05 h")
        s.remainingMinutes = nil
        #expect(presenter(s).remainingLine == nil)
        // the same text for the Live Activity
        #expect(StatusPresenter.remainingLine(minutes: 90) == "Restzeit 1:30 h")
        #expect(StatusPresenter.remainingLine(minutes: nil) == nil)
    }

    @Test func liveLinesHeating() {
        let forecast = Int(berlinDate(18, 42).timeIntervalSince1970)
        let c = SaunaActivityContent(mode: .sauna, state: .heating, currentTemperature: 62, targetTemperature: 80, forecastReadyAt: forecast)
        let lines = StatusPresenter.liveLines(c, now: now, tz: berlin)
        #expect(lines.title == "Sauna · heizt auf")
        #expect(lines.detail == "bereit ca. 18:42")
        var noForecast = c; noForecast.forecastReadyAt = nil
        #expect(StatusPresenter.liveLines(noForecast, now: now, tz: berlin).detail == nil)
    }

    @Test func liveLinesReadyAndOthers() {
        var c = SaunaActivityContent(mode: .sauna, state: .ready, currentTemperature: 80, targetTemperature: 80, remainingMinutes: 90)
        var lines = StatusPresenter.liveLines(c, now: now, tz: berlin)
        #expect(lines.title == "Sauna · bereit")
        #expect(lines.detail == "Restzeit 1:30 h")
        c.remainingMinutes = nil
        #expect(StatusPresenter.liveLines(c, now: now, tz: berlin).detail == nil)
        c.state = .off; c.mode = .infrared
        lines = StatusPresenter.liveLines(c, now: now, tz: berlin)
        #expect(lines.title == "Infrarot · aus")
        #expect(lines.detail == nil)
        c.state = .scheduled
        #expect(StatusPresenter.liveLines(c, now: now, tz: berlin).title == "Infrarot · Vorwahl")
        c.state = .offline
        #expect(StatusPresenter.liveLines(c, now: now, tz: berlin).title == "Infrarot · offline")
    }
}

@Test func onlyStopIsOfferedWhileOffline() {
    #expect(!StatusPresenter.acceptsCommands(.offline))
    for state: SaunaState? in [.off, .heating, .ready, .scheduled] {
        #expect(StatusPresenter.acceptsCommands(state), "state \(String(describing: state))")
    }
    #expect(!StatusPresenter.acceptsCommands(nil))
}

@Test func cabinCheckHintOnlyWhereAStartIsPossible() throws {
    var s = try statusFixture()
    let berlin = TimeZone(identifier: "Europe/Berlin")!
    func hint() -> String? { StatusPresenter(status: s, now: .now, timeZone: berlin).cabinCheckBanner }

    s.state = .off
    s.cabinCheckRequired = true
    #expect(hint()?.contains("Kabinenkontrolle") == true)
    s.state = .scheduled
    #expect(hint() != nil, "a scheduled start would fail as well")
    for state: SaunaState in [.heating, .ready, .offline] {
        s.state = state
        #expect(hint() == nil, "state \(state)")
    }
    s.state = .off
    s.cabinCheckRequired = false
    #expect(hint() == nil)
    s.cabinCheckRequired = nil
    #expect(hint() == nil, "an older bridge does not send the field")
}

@Test func cabinCheckFieldIsDecodedAndOptional() throws {
    #expect(try statusFixture().cabinCheckRequired == nil)
    var json = try JSONSerialization.jsonObject(with: fixture("status_heating")) as! [String: Any]
    json["cabin_check_required"] = true
    let s = try JSONDecoder.bridge.decode(StatusDTO.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(s.cabinCheckRequired == true)
}
