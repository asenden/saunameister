import Foundation
import Observation

/// The guarded start: the bridge only starts the sauna after Face ID (passkey) or the sauna PIN.
/// Every attempt uses a fresh one-time challenge; the PIN lives only for the duration of one call.
@MainActor @Observable
public final class StartCoordinator {
    public enum Phase: Equatable, Sendable {
        case idle
        case authorizing
        case needsPin(message: String?)
        case locked(until: Date)
        case done(StatusDTO)
        case failed(String)
    }

    public private(set) var phase: Phase = .idle

    @ObservationIgnored private let api: any BridgeAPI
    @ObservationIgnored private let passkeys: any PasskeyAuthorizing
    /// Scheduled start time "HH:MM" of the current flow, passed through unchanged; nil starts now.
    @ObservationIgnored private var at: String?
    /// Bumped by every attempt and by `cancel()`; answers of an older attempt are dropped.
    @ObservationIgnored private var generation = 0

    static let pinPrompt = "Bitte PIN eingeben."

    public init(api: any BridgeAPI, passkeys: any PasskeyAuthorizing) {
        self.api = api
        self.passkeys = passkeys
    }

    /// Tries the passkey first; without one (or when it fails) asks for the PIN.
    public func start(at: String?) async {
        self.at = at
        await attempt(.passkey)
    }

    /// Always fetches a new challenge. A PIN that is empty or not all digits never reaches the bridge.
    public func submitPin(_ pin: String) async {
        guard !pin.isEmpty, pin.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            phase = .needsPin(message: Self.pinPrompt)
            return
        }
        await attempt(.pin(pin))
    }

    public func cancel() {
        generation += 1
        at = nil
        phase = .idle
    }

    // MARK: private

    private enum Proof {
        case passkey
        case pin(String)
    }

    /// One start with a fresh challenge; after `invalid_challenge` exactly one more, then the error stands.
    private func attempt(_ proof: Proof) async {
        generation += 1
        let flow = generation
        phase = .authorizing
        for round in 1...2 {
            do {
                let challenge = try await api.startChallenge()
                guard flow == generation else { return }
                let startMethod = try await method(for: proof, challenge)
                guard flow == generation else { return }
                guard let startMethod else {
                    phase = .needsPin(message: nil)
                    return
                }
                let status = try await api.start(challengeID: challenge.challengeID, method: startMethod, at: at)
                guard flow == generation else { return }
                phase = .done(status)
                return
            } catch ClientError.bridge(let e) where e.code == "invalid_challenge" && round == 1 {
                guard flow == generation else { return }
                continue
            } catch {
                guard flow == generation else { return }
                phase = Self.phase(for: error)
                return
            }
        }
    }

    /// nil means: no passkey proof available, fall back to the PIN.
    private func method(for proof: Proof, _ challenge: StartChallenge) async throws -> StartMethod? {
        switch proof {
        case .pin(let pin):
            return .pin(pin)
        case .passkey:
            guard let json = challenge.passkeyOptions else { return nil }
            let options: AssertionOptions
            do { options = try AssertionOptions.parse(json) } catch { throw ClientError.decoding }
            // Never produce an assertion for another relying party (e.g. a bridge relaying it elsewhere).
            guard options.rpID == SaunaConfig.relyingParty else { return nil }
            // cancelled, unavailable or any other platform failure: the PIN is always an alternative
            guard let credential = try? await passkeys.assert(options) else { return nil }
            return .passkey(credentialJSON: credential)
        }
    }

    private static func phase(for error: any Error) -> Phase {
        if error is CancellationError { return .idle }
        switch error as? ClientError {
        case .bridge(let e):
            switch e.code {
            case "wrong_pin": return .needsPin(message: e.detail)
            case "passkey_invalid": return .needsPin(message: nil)
            case "start_locked": return e.until.map { .locked(until: $0) } ?? .failed(e.detail)
            default: return .failed(e.detail)
            }
        case .unreachable:
            return .failed("Dienst nicht erreichbar")   // never the raw transport text (may be proxy HTML)
        case .unauthorized:
            return .failed("Gerät nicht mehr gekoppelt.")
        case .decoding, nil:
            return .failed("Unerwartete Antwort vom Dienst")
        }
    }
}
