import Foundation

public enum Mode: String, Codable, CaseIterable, Sendable, CodingKeyRepresentable {
    case sauna, sanarium, infrared

    public var displayName: String {
        switch self {
        case .sauna: "Sauna"
        case .sanarium: "Sanarium"
        case .infrared: "Infrarot"
        }
    }

    public var temperatureRange: ClosedRange<Int> {
        switch self {
        case .sauna: 10...100
        case .sanarium: 40...75
        case .infrared: 20...65
        }
    }

    public var codingKey: any CodingKey { rawValue.codingKey }

    public init?<T: CodingKey>(codingKey: T) {
        self.init(rawValue: codingKey.stringValue)
    }
}

public enum SaunaState: String, Codable, Sendable {
    case off, scheduled, heating, ready, offline
}
