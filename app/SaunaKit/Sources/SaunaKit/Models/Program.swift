import Foundation

public struct Program: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var mode: Mode
    public var temperature: Int
    public var humLevel: Int
    public var irLevel: Int
    public var isDefault: Bool

    public init(id: String, name: String, mode: Mode, temperature: Int, humLevel: Int, irLevel: Int, isDefault: Bool) {
        self.id = id
        self.name = name
        self.mode = mode
        self.temperature = temperature
        self.humLevel = humLevel
        self.irLevel = irLevel
        self.isDefault = isDefault
    }

    enum CodingKeys: String, CodingKey {
        case id, name, mode, temperature
        case humLevel = "hum_level"
        case irLevel = "ir_level"
        case isDefault = "is_default"
    }
}
