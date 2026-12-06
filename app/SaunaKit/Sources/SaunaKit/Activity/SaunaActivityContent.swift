import Foundation

/// ContentState payload of the Live Activity. Decoded by ActivityKit with a plain
/// `JSONDecoder`, so times are Unix seconds (Int) and keys are explicit snake_case.
public struct SaunaActivityContent: Codable, Hashable, Sendable {
    public var mode: Mode
    public var state: SaunaState
    public var currentTemperature: Int?
    public var targetTemperature: Int
    public var humidity: Int?
    public var remainingMinutes: Int?
    public var forecastReadyAt: Int?
    public var readySince: Int?
    public var recent: [Int]

    public init(
        mode: Mode, state: SaunaState, currentTemperature: Int?, targetTemperature: Int,
        humidity: Int? = nil, remainingMinutes: Int? = nil, forecastReadyAt: Int? = nil,
        readySince: Int? = nil, recent: [Int] = []
    ) {
        self.mode = mode
        self.state = state
        self.currentTemperature = currentTemperature
        self.targetTemperature = targetTemperature
        self.humidity = humidity
        self.remainingMinutes = remainingMinutes
        self.forecastReadyAt = forecastReadyAt
        self.readySince = readySince
        self.recent = recent
    }

    enum CodingKeys: String, CodingKey {
        case mode, state, humidity, recent
        case currentTemperature = "current_temperature"
        case targetTemperature = "target_temperature"
        case remainingMinutes = "remaining_minutes"
        case forecastReadyAt = "forecast_ready_at"
        case readySince = "ready_since"
    }

    // Optionals must be encoded as explicit nulls: the contract lists every key.
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mode, forKey: .mode)
        try c.encode(state, forKey: .state)
        try c.encode(currentTemperature, forKey: .currentTemperature)
        try c.encode(targetTemperature, forKey: .targetTemperature)
        try c.encode(humidity, forKey: .humidity)
        try c.encode(remainingMinutes, forKey: .remainingMinutes)
        try c.encode(forecastReadyAt, forKey: .forecastReadyAt)
        try c.encode(readySince, forKey: .readySince)
        try c.encode(recent, forKey: .recent)
    }
}
