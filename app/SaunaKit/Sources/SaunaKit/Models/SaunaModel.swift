import Foundation
import Observation

/// Logic of the main screen. Every command takes the bridge's answer as the new `status`.
@MainActor @Observable
public final class SaunaModel {
    public private(set) var status: StatusDTO?
    public private(set) var isStale = false
    public private(set) var error: String?
    public private(set) var needsPairing = false
    /// The target the user asked for, shown until the bridge confirms (or rejects) it.
    public private(set) var pendingTarget: Int?

    @ObservationIgnored private let api: any BridgeAPI
    @ObservationIgnored private let credentials: any CredentialStore
    @ObservationIgnored private let snapshots: any SnapshotStore
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var targetTask: Task<Void, Never>?
    /// Bumped when a command starts and when it finishes; a poll that began earlier is discarded.
    @ObservationIgnored private var generation = 0

    static let debounce: Duration = .milliseconds(800)

    public init(
        api: any BridgeAPI,
        credentials: any CredentialStore,
        snapshots: any SnapshotStore,
        clock: @escaping () -> Date = Date.init,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.api = api
        self.credentials = credentials
        self.snapshots = snapshots
        self.clock = clock
        self.sleep = sleep
        // Show the last known status right away; it counts as stale until the first successful refresh.
        if let saved = snapshots.load() {
            status = saved.status
            isStale = true
        }
    }

    // MARK: reading

    public func refresh() async {
        guard !needsPairing else { return }
        let started = generation
        do {
            let reply = try await api.status()
            guard generation == started else { return }   // a command ran meanwhile: this answer is older
            apply(reply)
        } catch {
            guard generation == started || (error as? ClientError) == .unauthorized else { return }
            handle(error)
        }
    }

    /// Polls every 10 s while heating or ready, otherwise every 30 s. Ends on cancellation or unpairing.
    public func runForegroundLoop() async {
        while !Task.isCancelled && !needsPairing {
            await refresh()
            guard !needsPairing else { return }
            let active = status.map { $0.state == .heating || $0.state == .ready } ?? false
            do { try await sleep(active ? .seconds(10) : .seconds(30)) } catch { return }
        }
    }

    // MARK: commands

    public func setMode(_ mode: Mode) async {
        cancelPendingTarget()
        await send { try await $0.setMode(mode) }
    }

    public func adjustTarget(by delta: Int) {
        guard let status else { return }
        setTarget((pendingTarget ?? status.targets[status.mode] ?? status.targetTemperature) + delta)
    }

    /// Debounced by 0.8 s after the last call, clamped to the current mode's range.
    public func setTarget(_ value: Int) {
        guard !needsPairing, let mode = status?.mode else { return }
        let clamped = min(max(value, mode.temperatureRange.lowerBound), mode.temperatureRange.upperBound)
        pendingTarget = clamped
        targetTask?.cancel()
        let sleep = sleep
        targetTask = Task { [weak self] in
            do { try await sleep(Self.debounce) } catch { return }
            guard !Task.isCancelled, let self else { return }
            await self.sendTarget(clamped)
        }
    }

    /// Sanarium: humidity level; Infrarot: IR level; Sauna has none. Clamped to 1...10.
    public func setLevel(_ level: Int) async {
        guard let mode = status?.mode else { return }
        let level = min(max(level, 1), 10)
        switch mode {
        case .sanarium: await send { try await $0.setHumidity(level) }
        case .infrared: await send { try await $0.setIRLevel(level) }
        case .sauna: break
        }
    }

    public func setBathingTime(set: Bool, hours: Int, minutes: Int) async {
        await send { try await $0.setBathingTime(set: set, hours: hours, minutes: minutes) }
    }

    /// Switches the light on or off and keeps its brightness.
    public func setLight(_ which: LightKind, on: Bool) async {
        guard let state = lightState(which) else { return }
        await send { try await $0.setLight(which, on: on, brightness: state.brightness) }
    }

    public func setBrightness(_ which: LightKind, _ brightness: Int) async {
        guard let state = lightState(which) else { return }
        let brightness = min(max(brightness, 1), 10)
        await send { try await $0.setLight(which, on: state.on, brightness: brightness) }
    }

    /// Shown when Klafs rejects a command because the cabin is not connected to it.
    public static let offlineRejection =
        "Die Sauna ist nicht mit Klafs verbunden – der Befehl kam nicht an. Bitte direkt am Bedienteil bedienen."

    /// Never waits for, or depends on, any other request and ignores error state.
    public func stop() async {
        cancelPendingTarget()
        guard !needsPairing else { return }
        generation += 1
        defer { generation += 1 }
        do {
            apply(try await api.stop())
        } catch ClientError.decoding {
            await refresh()   // stopped, but the answer was unreadable: show the real state
        } catch {
            handle(error)
        }
    }

    /// Takes a status the bridge answered outside this model (guarded start, program selection)
    /// as the new truth: drops a pending target and any poll that began earlier.
    public func accept(_ new: StatusDTO) {
        cancelPendingTarget()
        generation += 1
        apply(new)
    }

    /// Test hook: waits for the debounced target request (if any) to finish.
    func waitForTargetSettled() async { await targetTask?.value }

    // MARK: plumbing

    public func lightState(_ which: LightKind) -> LightState? {
        status.map { which == .main ? $0.light : $0.sunset }
    }

    private func cancelPendingTarget() {
        targetTask?.cancel()
        targetTask = nil
        pendingTarget = nil
    }

    private func send(_ command: (any BridgeAPI) async throws -> StatusDTO) async {
        guard !needsPairing else { return }
        generation += 1
        defer { generation += 1 }
        do { apply(try await command(api)) } catch { handle(error) }
    }

    private func sendTarget(_ value: Int) async {
        guard !needsPairing else { return }
        generation += 1
        defer { generation += 1 }
        let mode = status?.mode
        let value = mode.map { min(max(value, $0.temperatureRange.lowerBound), $0.temperatureRange.upperBound) } ?? value
        do {
            let reply = try await api.setTemperature(value)
            guard !Task.isCancelled else { return }   // superseded by a newer target or by stop
            pendingTarget = nil
            apply(reply)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            pendingTarget = nil
            handle(error)
        }
    }

    private func apply(_ new: StatusDTO) {
        status = new
        isStale = false
        error = nil
        snapshots.save(new, at: clock())
    }

    private func handle(_ failure: any Error) {
        if failure is CancellationError { return }
        switch failure as? ClientError {
        case .unauthorized:
            credentials.clear()
            needsPairing = true
            cancelPendingTarget()
        case .bridge(let e):
            // Klafs' own text for an unreachable cabin ("Gerät/Sauna nicht verbunden") says too little
            error = e.code == "klafs_rejected" && status?.state == .offline ? Self.offlineRejection : e.detail
        case .unreachable:
            isStale = true
            error = "Dienst nicht erreichbar"   // never the raw transport text (may be proxy HTML)
        case .decoding, nil:
            error = "Unerwartete Antwort vom Dienst"
        }
    }
}
