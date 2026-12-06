import Foundation

/// Why a passkey ceremony did not produce a credential. Either way the PIN remains as fallback.
public enum PasskeyError: Error, Sendable, Equatable {
    /// The user dismissed the Face ID / passkey sheet.
    case cancelled
    /// No usable passkey on this device (none registered, removed, or passkeys unavailable).
    case unavailable
}

/// The platform passkey ceremonies (AuthenticationServices in the app; a fake in tests).
/// Both answer the credential as `WebAuthnJSON`, ready to send to the bridge.
public protocol PasskeyAuthorizing: Sendable {
    func assert(_ o: AssertionOptions) async throws -> String
    func register(_ o: RegistrationOptions) async throws -> String
}
