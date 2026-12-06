import Foundation

public struct SessionSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: Int
    public var startedAt: Date
    public var endedAt: Date?
    public var mode: Mode
    public var target: Int
    public var readyAt: Date?
    public var heatupMinutes: Int?
    public var maxTemperature: Int?

    public init(id: Int, startedAt: Date, endedAt: Date?, mode: Mode, target: Int, readyAt: Date?, heatupMinutes: Int?, maxTemperature: Int?) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.mode = mode
        self.target = target
        self.readyAt = readyAt
        self.heatupMinutes = heatupMinutes
        self.maxTemperature = maxTemperature
    }

    enum CodingKeys: String, CodingKey {
        case id, mode, target
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case readyAt = "ready_at"
        case heatupMinutes = "heatup_minutes"
        case maxTemperature = "max_temperature"
    }
}

public struct CurvePoint: Codable, Sendable, Equatable {
    public var at: Date
    public var temperature: Int?
    public var target: Int?
    public var humidity: Int?

    public init(at: Date, temperature: Int?, target: Int?, humidity: Int?) {
        self.at = at
        self.temperature = temperature
        self.target = target
        self.humidity = humidity
    }
}

/// Session fields plus the temperature curve (`GET /history/{id}`).
public struct SessionDetail: Codable, Sendable, Equatable, Identifiable {
    public var summary: SessionSummary
    public var points: [CurvePoint]

    public var id: Int { summary.id }
    public var mode: Mode { summary.mode }
    public var heatupMinutes: Int? { summary.heatupMinutes }
    public var maxTemperature: Int? { summary.maxTemperature }

    public init(summary: SessionSummary, points: [CurvePoint]) {
        self.summary = summary
        self.points = points
    }

    private enum PointsKey: String, CodingKey { case points }

    public init(from decoder: any Decoder) throws {
        summary = try SessionSummary(from: decoder)
        points = try decoder.container(keyedBy: PointsKey.self).decode([CurvePoint].self, forKey: .points)
    }

    public func encode(to encoder: any Encoder) throws {
        try summary.encode(to: encoder)
        var c = encoder.container(keyedBy: PointsKey.self)
        try c.encode(points, forKey: .points)
    }
}
