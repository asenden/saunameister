import Foundation

/// Answer of `POST /start/challenge` and `POST /passkeys/challenge`.
/// `passkeyOptions` is the WebAuthn options JSON as a string (nil when no passkey is registered
/// or for the PIN-only registration challenge); it is not parsed here.
public struct StartChallenge: Codable, Sendable, Equatable {
    public var challengeID: String
    public var expiresAt: Date
    public var passkeyOptions: String?

    public init(challengeID: String, expiresAt: Date, passkeyOptions: String? = nil) {
        self.challengeID = challengeID
        self.expiresAt = expiresAt
        self.passkeyOptions = passkeyOptions
    }

    enum CodingKeys: String, CodingKey {
        case challengeID = "challenge_id"
        case expiresAt = "expires_at"
        case passkeyOptions = "passkey_options"
    }
}

/// How a start request is confirmed.
public enum StartMethod: Sendable, Equatable {
    case pin(String)
    case passkey(credentialJSON: String)
}

public enum LightKind: String, Sendable, Equatable, CaseIterable {
    case main, sunset
}

/// Answer of `POST /pairing-codes`.
public struct PairingCode: Codable, Sendable, Equatable {
    public var code: String
    public var expiresAt: Date
    public var qrPayload: String

    public init(code: String, expiresAt: Date, qrPayload: String) {
        self.code = code
        self.expiresAt = expiresAt
        self.qrPayload = qrPayload
    }

    enum CodingKeys: String, CodingKey {
        case code
        case expiresAt = "expires_at"
        case qrPayload = "qr_payload"
    }
}
