import Foundation
import Synchronization

/// The last known status plus when it was saved. Read by the widgets.
public struct Snapshot: Codable, Sendable, Equatable {
    public var status: StatusDTO
    public var savedAt: Date

    public init(status: StatusDTO, savedAt: Date) {
        self.status = status
        self.savedAt = savedAt
    }
}

public protocol SnapshotStore: Sendable {
    func load() -> Snapshot?
    func save(_ status: StatusDTO, at: Date)
}

/// Stores `snapshot.json` in the App Group container shared by app and widgets.
public struct AppGroupSnapshotStore: SnapshotStore {
    private let appGroup: String

    public init(appGroup: String = SaunaConfig.appGroup) {
        self.appGroup = appGroup
    }

    private var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("snapshot.json")
    }

    public func load() -> Snapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder.bridge.decode(Snapshot.self, from: data)
    }

    public func save(_ status: StatusDTO, at: Date) {
        guard let url = fileURL,
              let data = try? JSONEncoder.bridge.encode(Snapshot(status: status, savedAt: at)) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// Non-persistent store for tests and previews.
public final class InMemorySnapshotStore: SnapshotStore {
    private let storage: Mutex<Snapshot?>

    public init(_ initial: Snapshot? = nil) {
        storage = Mutex(initial)
    }

    public func load() -> Snapshot? { storage.withLock { $0 } }
    public func save(_ status: StatusDTO, at: Date) {
        storage.withLock { $0 = Snapshot(status: status, savedAt: at) }
    }
}
