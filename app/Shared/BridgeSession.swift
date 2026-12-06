import Foundation
import SaunaKit

/// Builds the bridge client from stored credentials, the same way for the app, the push handlers
/// and the Live Activity's stop intent. The bridge host is pinned: credentials for any other host
/// count as unpaired.
enum BridgeSession {
    /// The stored credentials if they belong to the pinned bridge.
    static func pairedCredentials(in store: any CredentialStore) -> Credentials? {
        guard let saved = store.load(), saved.host == SaunaConfig.relyingParty else { return nil }
        return saved
    }

    /// Client for `https://<host>/api/v1`; the token is read from the store on every request.
    static func client(host: String, credentials store: any CredentialStore) -> BridgeClient {
        BridgeClient(
            baseURL: URL(string: "https://\(host)/api/v1") ?? SaunaConfig.apiBase,
            token: { store.load()?.token })
    }

    /// Client for the paired bridge from the shared keychain, nil when not paired.
    static func pairedClient(credentials store: any CredentialStore = KeychainCredentialStore.shared()) -> BridgeClient? {
        pairedCredentials(in: store).map { client(host: $0.host, credentials: store) }
    }
}
