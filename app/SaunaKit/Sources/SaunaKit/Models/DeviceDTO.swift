import Foundation

public struct DeviceDTO: Codable, Sendable, Equatable, Identifiable {
    public var id: Int
    public var name: String
    public var person: String
    public var lastSeen: Date?
    public var isMe: Bool

    public init(id: Int, name: String, person: String, lastSeen: Date?, isMe: Bool) {
        self.id = id
        self.name = name
        self.person = person
        self.lastSeen = lastSeen
        self.isMe = isMe
    }

    enum CodingKeys: String, CodingKey {
        case id, name, person
        case lastSeen = "last_seen"
        case isMe = "is_me"
    }
}
