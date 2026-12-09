import Foundation

public struct BathingTime: Codable, Sendable, Equatable {
    public var set: Bool
    public var hours: Int
    public var minutes: Int

    public init(set: Bool, hours: Int, minutes: Int) {
        self.set = set
        self.hours = hours
        self.minutes = minutes
    }
}

public struct LightState: Codable, Sendable, Equatable {
    public var on: Bool
    public var brightness: Int

    public init(on: Bool, brightness: Int) {
        self.on = on
        self.brightness = brightness
    }
}

public struct SessionRef: Codable, Sendable, Equatable {
    public var id: Int
    public var startedAt: Date
    public var readyAt: Date?

    public init(id: Int, startedAt: Date, readyAt: Date?) {
        self.id = id
        self.startedAt = startedAt
        self.readyAt = readyAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case startedAt = "started_at"
        case readyAt = "ready_at"
    }
}

public struct StatusDTO: Codable, Sendable, Equatable {
    public var mode: Mode
    public var state: SaunaState
    public var connected: Bool
    public var currentTemperature: Int?
    public var currentHumidity: Int?
    public var targetTemperature: Int
    public var targets: [Mode: Int]
    public var humLevel: Int
    public var irLevel: Int
    public var scheduledStart: String?
    public var bathingTime: BathingTime
    public var remainingMinutes: Int?
    public var light: LightState
    public var sunset: LightState
    public var session: SessionRef?
    public var forecastReadyAt: Date?
    public var updatedAt: Date?
    public var bridgeStatus: String
    /// Klafs' remote-start release from the panel ("Kabinenkontrolle") has run out.
    /// Missing from bridges before 2026-12-09, hence optional.
    public var cabinCheckRequired: Bool?

    public init(
        mode: Mode, state: SaunaState, connected: Bool = true,
        currentTemperature: Int? = nil, currentHumidity: Int? = nil,
        targetTemperature: Int, targets: [Mode: Int],
        humLevel: Int = 0, irLevel: Int = 0, scheduledStart: String? = nil,
        bathingTime: BathingTime = BathingTime(set: false, hours: 0, minutes: 30),
        remainingMinutes: Int? = nil,
        light: LightState = LightState(on: false, brightness: 10),
        sunset: LightState = LightState(on: false, brightness: 10),
        session: SessionRef? = nil, forecastReadyAt: Date? = nil, updatedAt: Date? = nil,
        bridgeStatus: String = "ok", cabinCheckRequired: Bool? = nil
    ) {
        self.mode = mode
        self.state = state
        self.connected = connected
        self.currentTemperature = currentTemperature
        self.currentHumidity = currentHumidity
        self.targetTemperature = targetTemperature
        self.targets = targets
        self.humLevel = humLevel
        self.irLevel = irLevel
        self.scheduledStart = scheduledStart
        self.bathingTime = bathingTime
        self.remainingMinutes = remainingMinutes
        self.light = light
        self.sunset = sunset
        self.session = session
        self.forecastReadyAt = forecastReadyAt
        self.updatedAt = updatedAt
        self.bridgeStatus = bridgeStatus
        self.cabinCheckRequired = cabinCheckRequired
    }

    enum CodingKeys: String, CodingKey {
        case mode, state, connected, targets, light, sunset, session
        case currentTemperature = "current_temperature"
        case currentHumidity = "current_humidity"
        case targetTemperature = "target_temperature"
        case humLevel = "hum_level"
        case irLevel = "ir_level"
        case scheduledStart = "scheduled_start"
        case bathingTime = "bathing_time"
        case remainingMinutes = "remaining_minutes"
        case forecastReadyAt = "forecast_ready_at"
        case updatedAt = "updated_at"
        case bridgeStatus = "bridge_status"
        case cabinCheckRequired = "cabin_check_required"
    }
}

public extension JSONDecoder {
    static var bridge: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

public extension JSONEncoder {
    static var bridge: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }
}
