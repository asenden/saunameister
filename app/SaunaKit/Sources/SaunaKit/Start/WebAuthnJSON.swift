import Foundation

/// Unpadded base64url (RFC 4648 §5), the byte encoding of WebAuthn JSON.
public enum Base64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Accepts padded and unpadded input; nil for anything that is not base64url.
    public static func decode(_ string: String) -> Data? {
        guard !string.contains(where: { $0 == "+" || $0 == "/" }) else { return nil }
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }
}

/// A base64url field of options JSON; fails decoding when the text is not base64url.
private struct Base64URLBytes: Decodable {
    let data: Data

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let data = Base64URL.decode(try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not base64url")
        }
        self.data = data
    }
}

/// The bridge's `passkey_options` of a start challenge (py_webauthn authentication options JSON).
public struct AssertionOptions: Sendable, Equatable {
    public var challenge: Data
    public var rpID: String

    public init(challenge: Data, rpID: String) {
        self.challenge = challenge
        self.rpID = rpID
    }

    public static func parse(_ json: String) throws -> AssertionOptions {
        struct Wire: Decodable {
            let challenge: Base64URLBytes
            let rpId: String
        }
        let wire = try JSONDecoder().decode(Wire.self, from: Data(json.utf8))
        return AssertionOptions(challenge: wire.challenge.data, rpID: wire.rpId)
    }
}

/// The bridge's answer of `POST /passkeys/options`: py_webauthn registration options JSON plus
/// `challenge_id`, the registration challenge to send back with the new credential.
public struct RegistrationOptions: Sendable, Equatable {
    public var challenge: Data
    public var rpID: String
    public var userID: Data
    public var userName: String
    public var challengeID: String

    public init(challenge: Data, rpID: String, userID: Data, userName: String, challengeID: String) {
        self.challenge = challenge
        self.rpID = rpID
        self.userID = userID
        self.userName = userName
        self.challengeID = challengeID
    }

    public static func parse(_ json: String) throws -> RegistrationOptions {
        struct Wire: Decodable {
            struct RP: Decodable { let id: String }
            struct User: Decodable { let id: Base64URLBytes; let name: String }
            let challenge: Base64URLBytes
            let rp: RP
            let user: User
            let challenge_id: String
        }
        let wire = try JSONDecoder().decode(Wire.self, from: Data(json.utf8))
        return RegistrationOptions(
            challenge: wire.challenge.data, rpID: wire.rp.id,
            userID: wire.user.id.data, userName: wire.user.name, challengeID: wire.challenge_id
        )
    }
}

/// W3C `PublicKeyCredential` JSON as py_webauthn's `parse_authentication_credential_json` and
/// `parse_registration_credential_json` read it: binary fields base64url, `type` "public-key".
public enum WebAuthnJSON {
    public static func assertion(
        credentialID: Data, clientDataJSON: Data, authenticatorData: Data, signature: Data, userHandle: Data?
    ) -> String {
        struct Response: Encodable {
            let clientDataJSON: String
            let authenticatorData: String
            let signature: String
            let userHandle: String?
        }
        return encode(credentialID, Response(
            clientDataJSON: Base64URL.encode(clientDataJSON),
            authenticatorData: Base64URL.encode(authenticatorData),
            signature: Base64URL.encode(signature),
            userHandle: userHandle.map(Base64URL.encode)
        ))
    }

    public static func registration(credentialID: Data, clientDataJSON: Data, attestationObject: Data) -> String {
        struct Response: Encodable {
            let clientDataJSON: String
            let attestationObject: String
        }
        return encode(credentialID, Response(
            clientDataJSON: Base64URL.encode(clientDataJSON),
            attestationObject: Base64URL.encode(attestationObject)
        ))
    }

    private struct NoExtensions: Encodable {}

    private struct Credential<Response: Encodable>: Encodable {
        let id: String
        let rawId: String
        let type = "public-key"
        let authenticatorAttachment = "platform"
        let clientExtensionResults = NoExtensions()
        let response: Response
    }

    private static func encode<R: Encodable>(_ credentialID: Data, _ response: R) -> String {
        let id = Base64URL.encode(credentialID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Only strings and nested objects: encoding cannot fail.
        let data = try! encoder.encode(Credential(id: id, rawId: id, response: response))
        return String(decoding: data, as: UTF8.self)
    }
}
