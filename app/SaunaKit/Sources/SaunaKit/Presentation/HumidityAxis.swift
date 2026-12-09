import Foundation

/// A second y-axis for humidity in the session chart. Swift Charts has a single y-scale, so humidity
/// is drawn on the temperature scale: both axes are split into four equal steps and share the grid.
public struct HumidityAxis: Equatable, Sendable {
    /// Top of the temperature scale (°C), a multiple of 20.
    public let temperatureTop: Int
    /// Top of the humidity scale (%), a multiple of 20 between 40 and 100.
    public let humidityTop: Int

    public init(maxTemperature: Int, maxHumidity: Int) {
        temperatureTop = max(20, Self.roundUp(maxTemperature + 5))
        humidityTop = min(100, max(40, Self.roundUp(maxHumidity + 5)))
    }

    /// Only a Sanarium session with at least one humidity reading gets the humidity axis.
    public init?(mode: Mode, target: Int, points: [CurvePoint]) {
        let humidity = points.compactMap(\.humidity)
        guard mode == .sanarium, let maxHumidity = humidity.max() else { return nil }
        let maxTemperature = max(target, points.compactMap(\.temperature).max() ?? 0)
        self.init(maxTemperature: maxTemperature, maxHumidity: maxHumidity)
    }

    /// Grid positions on the temperature scale: 0, ¼, ½, ¾ and the top.
    public var tickPositions: [Int] { (0...4).map { temperatureTop * $0 / 4 } }

    /// The humidity (%) shown at a grid position.
    public func humidityLabel(atPosition position: Int) -> Int { position * humidityTop / temperatureTop }

    /// Where a humidity value sits on the temperature scale.
    public func plotted(humidity: Int) -> Double { Double(humidity * temperatureTop) / Double(humidityTop) }

    private static func roundUp(_ value: Int) -> Int { (value + 19) / 20 * 20 }
}
