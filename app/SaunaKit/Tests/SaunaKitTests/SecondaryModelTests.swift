import Foundation
import Testing
@testable import SaunaKit

private let creds = Credentials(deviceID: 1, token: "t", host: "h")

private func programs() throws -> [Program] {
    try JSONDecoder.bridge.decode([Program].self, from: fixture("programs"))
}

private func devices() throws -> [DeviceDTO] {
    try JSONDecoder.bridge.decode([DeviceDTO].self, from: fixture("devices"))
}

private func freshDefaults() -> UserDefaults { UserDefaults(suiteName: "test-\(UUID())")! }

// MARK: programs

@MainActor @Test func programsGroupedInModeOrder() async throws {
    let api = FakeBridge(); api.programList = try programs().reversed()
    let m = ProgramsModel(api: api)
    await m.load()
    #expect(m.programs.count == 21)
    #expect(m.grouped.map(\.0) == [.sauna, .sanarium, .infrared])
    #expect(m.grouped.map(\.1.count) == [8, 8, 5])
    // within a mode the bridge order is kept
    let expected = api.programList.filter { $0.mode == .sauna }.map(\.id)
    #expect(m.grouped[0].1.map(\.id) == expected)
}

@MainActor @Test func emptyProgramNameRejected() async throws {
    let api = FakeBridge(); api.programList = try programs()
    let m = ProgramsModel(api: api)
    await m.load()
    await m.add(name: "   \n")
    #expect(m.error == "Name darf nicht leer sein.")
    await m.rename(m.programs[0], to: "")
    #expect(m.error == "Name darf nicht leer sein.")
    #expect(!api.calls.contains { $0.hasPrefix("addProgram") || $0.hasPrefix("renameProgram") })
}

@MainActor @Test func programMutationsTrimAndReplaceList() async throws {
    let api = FakeBridge(); api.programList = try programs()
    let m = ProgramsModel(api: api)
    await m.load()
    await m.add(name: "  Abend ")
    #expect(api.calls.last == "addProgram(Abend)")
    #expect(m.programs.count == 22)
    let first = m.programs[0]
    await m.rename(first, to: " Neu ")
    #expect(api.calls.last == "renameProgram(\(first.id),Neu)")
    #expect(m.programs[0].name == "Neu")
    await m.delete(first)
    #expect(m.programs.count == 21)
    #expect(!m.programs.contains { $0.id == first.id })
}

@MainActor @Test func selectReturnsStatusAndMapsErrors() async throws {
    let api = FakeBridge(); api.programList = try programs()
    let m = ProgramsModel(api: api)
    await m.load()
    let status = await m.select(m.programs[2])
    #expect(status == api.status)
    #expect(api.calls.last == "selectProgram(\(m.programs[2].id))")
    api.failNext("selectProgram", .unreachable("x"))
    #expect(await m.select(m.programs[2]) == nil)
    #expect(m.error == "Dienst nicht erreichbar")
}

@MainActor @Test func programsUnauthorizedSetsNeedsPairing() async {
    let api = FakeBridge(); api.failNext("programs", .unauthorized)
    let m = ProgramsModel(api: api)
    await m.load()
    #expect(m.needsPairing)
}

// MARK: history

@MainActor @Test func historyLoadsAndFetchesDetail() async throws {
    let api = FakeBridge()
    let detail = try JSONDecoder.bridge.decode(SessionDetail.self, from: fixture("session_detail"))
    api.sessionList = [detail.summary]
    api.sessionDetails[detail.id] = detail
    let m = HistoryModel(api: api)
    await m.load()
    #expect(m.sessions == [detail.summary])
    #expect(await m.detail(id: detail.id) == detail)
    #expect(await m.detail(id: 999) == nil)
    #expect(m.error == "Unerwartete Antwort vom Dienst")
}

@MainActor @Test func historyBridgeErrorShowsDetail() async {
    let api = FakeBridge(); api.failNext("sessions", .bridge(BridgeError(code: "x", detail: "kaputt")))
    let m = HistoryModel(api: api)
    await m.load()
    #expect(m.error == "kaputt")
    #expect(!m.isLoading)
}

// MARK: settings

@MainActor private func settings(
    _ api: FakeBridge, _ store: InMemoryCredentialStore = InMemoryCredentialStore(creds),
    defaults: UserDefaults = freshDefaults()
) -> SettingsModel {
    SettingsModel(api: api, credentials: store, defaults: defaults)
}

@MainActor @Test func revokingSelfClearsCredentials() async throws {
    let api = FakeBridge(); api.deviceList = try devices()
    let store = InMemoryCredentialStore(creds)
    let m = settings(api, store)
    await m.loadDevices()
    let me = try #require(m.devices.first { $0.isMe })
    await m.revoke(me)
    #expect(api.revokedDevices == [me.id])
    #expect(store.load() == nil)
    #expect(m.needsPairing)
}

@MainActor @Test func revokingOtherDeviceReloadsAndKeepsCredentials() async throws {
    let api = FakeBridge(); api.deviceList = try devices()
    let store = InMemoryCredentialStore(creds)
    let m = settings(api, store)
    await m.loadDevices()
    let other = try #require(m.devices.first { !$0.isMe })
    api.deviceList = api.deviceList.filter { $0.id != other.id }
    await m.revoke(other)
    #expect(store.load() == creds)
    #expect(!m.needsPairing)
    #expect(m.devices.count == 1)
}

@MainActor @Test func prefToggleSendsOnlyPrefs() async throws {
    let api = FakeBridge()
    let m = settings(api)
    #expect(m.prefs == [
        "session_started": true, "ready": true, "session_ended": true, "start_failed": true, "not_rising": true,
        "module_offline": true, "sauna_offline": true, "klafs_login_failed": true])
    await m.setPref("not_rising", false)
    #expect(api.pushUpdates == [.init(apnsToken: nil, pushToStartToken: nil, activityToken: nil, prefs: ["not_rising": false])])
    let body = try JSONEncoder().encode(api.pushUpdates[0].prefs)
    #expect(String(decoding: body, as: UTF8.self) == #"{"not_rising":false}"#)
    #expect(m.prefs["not_rising"] == false)
}

@MainActor @Test func prefPersistsLocallyAndRollsBackOnFailure() async throws {
    let defaults = freshDefaults()
    let api = FakeBridge()
    let m = settings(api, defaults: defaults)
    await m.setPref("ready", false)
    #expect(settings(api, defaults: defaults).prefs["ready"] == false)
    api.failNext("updatePush", .unreachable("x"))
    await m.setPref("start_failed", false)
    #expect(m.prefs["start_failed"] == true)
    #expect(m.error == "Dienst nicht erreichbar")
    #expect(settings(api, defaults: defaults).prefs["start_failed"] == true)
}

@MainActor @Test func newPairingStartsWithAllPrefsOn() async throws {
    // A new bridge device row has every kind on; the saved toggles of the old row must not linger.
    let defaults = freshDefaults()
    let api = FakeBridge()
    await settings(api, defaults: defaults).setPref("ready", false)
    SettingsModel.clearSavedPrefs(in: defaults)
    #expect(settings(api, defaults: defaults).prefs.values.allSatisfy { $0 })
    #expect(defaults.dictionary(forKey: "notificationPrefs") == nil)
}

@MainActor @Test func prefTitlesCoverAllKinds() {
    #expect(SettingsModel.prefTitles.map(\.key) == [
        "session_started", "ready", "session_ended", "start_failed", "not_rising",
        "module_offline", "sauna_offline", "klafs_login_failed"])
    #expect(SettingsModel.prefTitles.map(\.title) == [
        "Saunagang gestartet", "Sauna ist bereit", "Saunagang beendet",
        "Start nicht angekommen", "Temperatur steigt nicht",
        "WLAN-Modul offline", "Sauna 15 min offline", "Klafs-Anmeldung fehlgeschlagen"])
}

@MainActor @Test func newPairingCodeReturnsCodeOrNil() async {
    let api = FakeBridge()
    let m = settings(api)
    #expect(await m.newPairingCode() == api.pairing)
    api.failNext("pairingCode", .bridge(BridgeError(code: "x", detail: "nope")))
    #expect(await m.newPairingCode() == nil)
    #expect(m.error == "nope")
}

@MainActor @Test func passkeyRegistrationUsesWebauthnChallengeFromOptions() async throws {
    let api = FakeBridge(challenges: ["pin-challenge"])
    api.registrationOptions = try fixtureString("passkey_registration_options")
    let passkeys = FakePasskeys()
    let m = settings(api)
    let ok = await m.registerPasskey(pin: "1234", userName: "iPhone", passkeys: passkeys)
    #expect(ok)
    #expect(api.calls.filter { $0.hasPrefix("passkey") || $0.hasPrefix("registerPasskey") }
        == ["passkeyChallenge", "passkeyOptions(pin-challenge)", "registerPasskey(reg-1)"])
    #expect(api.passkeyOptionRequests == [.init(challengeID: "pin-challenge", pin: "1234", userName: "iPhone")])
    #expect(passkeys.registrations.map(\.challengeID) == ["reg-1"])
    #expect(api.registeredCredentials == [#"{"id":"credential"}"#])
}

@MainActor @Test func passkeyRegistrationWrongPinShowsDetail() async {
    let api = FakeBridge()
    api.failNext("passkeyOptions", .bridge(BridgeError(code: "x", detail: "PIN falsch")))
    let passkeys = FakePasskeys()
    let m = settings(api)
    #expect(await m.registerPasskey(pin: "0000", userName: "x", passkeys: passkeys) == false)
    #expect(m.error == "PIN falsch")
    #expect(passkeys.registrations.isEmpty)
}

@MainActor @Test func passkeyCancelledIsSilent() async throws {
    let api = FakeBridge()
    api.registrationOptions = try fixtureString("passkey_registration_options")
    let m = settings(api)
    let ok = await m.registerPasskey(pin: "1234", userName: "x", passkeys: FakePasskeys(result: .failure(.cancelled)))
    #expect(!ok)
    #expect(m.error == nil)
    #expect(!api.calls.contains { $0.hasPrefix("registerPasskey") })
}

@MainActor @Test func passkeyRegistrationForForeignRelyingPartyIsRefused() async throws {
    let api = FakeBridge()
    api.registrationOptions = try fixtureString("passkey_registration_options")
        .replacingOccurrences(of: "sauna.jb23.myds.me", with: "evil.com")
    let passkeys = FakePasskeys()
    let m = settings(api)
    #expect(await m.registerPasskey(pin: "1234", userName: "x", passkeys: passkeys) == false)
    #expect(passkeys.registrations.isEmpty)
    #expect(m.error == "Passkey nicht verfügbar")
    #expect(!api.calls.contains { $0.hasPrefix("registerPasskey") })
}
