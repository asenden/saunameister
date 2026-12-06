import AuthenticationServices
import SaunaKit
import UIKit

/// Passkey ceremonies with AuthenticationServices for the relying party `SaunaConfig.relyingParty`.
/// Options for any other relying party are refused (`.unavailable`, so the PIN remains).
/// The user dismissing Face ID maps to `.cancelled`, every other failure to `.unavailable`.
struct PlatformPasskeys: PasskeyAuthorizing {
    func assert(_ o: AssertionOptions) async throws -> String {
        try await Self.assertion(o)
    }

    func register(_ o: RegistrationOptions) async throws -> String {
        try await Self.registration(o)
    }

    @MainActor
    private static func assertion(_ o: AssertionOptions) async throws -> String {
        guard o.rpID == SaunaConfig.relyingParty else { throw PasskeyError.unavailable }
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: SaunaConfig.relyingParty)
        let request = provider.createCredentialAssertionRequest(challenge: o.challenge)
        request.userVerificationPreference = .required
        let authorization = try await PasskeyRequest().perform(request)
        guard let credential = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion else {
            throw PasskeyError.unavailable
        }
        return WebAuthnJSON.assertion(
            credentialID: credential.credentialID,
            clientDataJSON: credential.rawClientDataJSON,
            authenticatorData: credential.rawAuthenticatorData,
            signature: credential.signature,
            userHandle: credential.userID)
    }

    @MainActor
    private static func registration(_ o: RegistrationOptions) async throws -> String {
        guard o.rpID == SaunaConfig.relyingParty else { throw PasskeyError.unavailable }
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: SaunaConfig.relyingParty)
        let request = provider.createCredentialRegistrationRequest(challenge: o.challenge, name: o.userName, userID: o.userID)
        request.userVerificationPreference = .required
        let authorization = try await PasskeyRequest().perform(request)
        guard let credential = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialRegistration,
              let attestation = credential.rawAttestationObject
        else { throw PasskeyError.unavailable }
        return WebAuthnJSON.registration(
            credentialID: credential.credentialID,
            clientDataJSON: credential.rawClientDataJSON,
            attestationObject: attestation)
    }
}

/// One `ASAuthorizationController` run as an async call. Keeps itself (and the controller) alive
/// until the delegate answers.
@MainActor
private final class PasskeyRequest: NSObject, ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<ASAuthorization, any Error>?
    private var controller: ASAuthorizationController?

    func perform(_ request: ASAuthorizationRequest) async throws -> ASAuthorization {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let controller = ASAuthorizationController(authorizationRequests: [request])
            controller.delegate = self
            controller.presentationContextProvider = self
            self.controller = controller
            controller.performRequests()
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        finish(.success(authorization))
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: any Error) {
        let canceled = (error as? ASAuthorizationError)?.code == .canceled
        finish(.failure(canceled ? PasskeyError.cancelled : PasskeyError.unavailable))
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        if let window = windows.first(where: \.isKeyWindow) ?? windows.first { return window }
        guard let scene = scenes.first else { preconditionFailure("Passkey requested without a window scene") }
        return ASPresentationAnchor(windowScene: scene)
    }

    private func finish(_ result: Result<ASAuthorization, any Error>) {
        continuation?.resume(with: result)
        continuation = nil
        controller = nil
    }
}
