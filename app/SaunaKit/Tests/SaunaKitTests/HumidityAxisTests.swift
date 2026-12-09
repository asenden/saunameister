import Testing
@testable import SaunaKit

@Suite struct HumidityAxisTests {
    @Test func scalesRoundUpWithHeadroomInStepsOfTwenty() {
        let axis = HumidityAxis(maxTemperature: 74, maxHumidity: 45)
        #expect(axis.temperatureTop == 80)
        #expect(axis.humidityTop == 60)
        #expect(axis.tickPositions == [0, 20, 40, 60, 80])
        #expect(axis.tickPositions.map(axis.humidityLabel(atPosition:)) == [0, 15, 30, 45, 60])
    }

    @Test func humidityIsDrawnOnTheTemperatureScale() {
        let axis = HumidityAxis(maxTemperature: 74, maxHumidity: 45)
        #expect(axis.plotted(humidity: 30) == 40)
        #expect(axis.plotted(humidity: 60) == 80)
    }

    @Test func humidityScaleStaysBetweenFortyAndHundred() {
        #expect(HumidityAxis(maxTemperature: 60, maxHumidity: 3).humidityTop == 40)
        #expect(HumidityAxis(maxTemperature: 60, maxHumidity: 98).humidityTop == 100)
    }

    @Test func onlyForSanariumWithHumidityReadings() {
        let wet = [CurvePoint(at: .now, temperature: 50, target: 60, humidity: 40)]
        let dry = [CurvePoint(at: .now, temperature: 50, target: 60, humidity: nil)]
        #expect(HumidityAxis(mode: .sanarium, target: 60, points: wet) == HumidityAxis(maxTemperature: 60, maxHumidity: 40))
        #expect(HumidityAxis(mode: .sanarium, target: 60, points: dry) == nil)
        #expect(HumidityAxis(mode: .sauna, target: 80, points: wet) == nil)
    }
}
