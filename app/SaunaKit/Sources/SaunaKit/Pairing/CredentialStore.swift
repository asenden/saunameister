import Foundation
import Synchronization

public struct Credentials: Codable, Sendable, Equatable {
    public let deviceID: Int
    public let token: String
    public let host: String

    public init(deviceID: Int, token: String, host: String) {
        self.deviceID = deviceID
        self.token = token
        self.host = host
    }
}

public protocol CredentialStore: Sendable {
    func load() -> Credentials?
    func save(_ credentials: Credentials) throws
    func clear()
}

/// Non-persistent store for tests and previews.
public final class InMemoryCredentialStore: CredentialStore {
    private let storage: Mutex<Credentials?>

    public init(_ initial: Credentials? = nil) {
        storage = Mutex(initial)
    }

    public func load() -> Credentials? { storage.withLock { $0 } }
    public func save(_ credentials: Credentials) throws { storage.withLock { $0 = credentials } }
    public func clear() { storage.withLock { $0 = nil } }
}
