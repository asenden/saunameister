import Charts
import SaunaKit
import SwiftUI

/// Temperature curve of a session (`LineMark`) with the target as a dashed `RuleMark`.
/// A Sanarium session with humidity readings also gets the humidity curve: humidity on the left axis,
/// temperature on the right, both on one shared grid (see `HumidityAxis`).
struct SessionChart: View {
    let detail: SessionDetail

    private static let warm = Color(red: 1.0, green: 0.56, blue: 0.18)
    private static let wet = ModeTheme(.sanarium).accent

    private var measured: [(at: Date, temperature: Int)] {
        detail.points.compactMap { point in point.temperature.map { (point.at, $0) } }
    }

    private var humidity: [(at: Date, humidity: Int)] {
        detail.points.compactMap { point in point.humidity.map { (point.at, $0) } }
    }

    var body: some View {
        if let axis = HumidityAxis(mode: detail.mode, target: detail.summary.target, points: detail.points) {
            withHumidity(axis)
        } else {
            temperatureOnly
        }
    }

    private var temperatureOnly: some View {
        Chart {
            temperatureLine(ModeTheme(detail.mode).accent)
            targetLine
        }
        .chartXAxis { timeAxis }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel { if let t = value.as(Int.self) { Text("\(t)°") } }
            }
        }
        .overlay(alignment: .topLeading) { legend(showsHumidity: false) }
        .accessibilityLabel("Temperaturverlauf")
    }

    private func withHumidity(_ axis: HumidityAxis) -> some View {
        Chart {
            ForEach(humidity, id: \.at) { point in
                LineMark(
                    x: .value("Zeit", point.at),
                    y: .value("Wert", axis.plotted(humidity: point.humidity)),
                    series: .value("Reihe", "Feuchte"))
                .interpolationMethod(.monotone)
                .foregroundStyle(Self.wet)
                .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
            }
            temperatureLine(Self.warm)
            targetLine
        }
        .chartYScale(domain: 0...axis.temperatureTop)
        .chartXAxis { timeAxis }
        .chartYAxis {
            AxisMarks(position: .leading, values: axis.tickPositions) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let p = value.as(Int.self) {
                        Text("\(axis.humidityLabel(atPosition: p)) %").foregroundStyle(Self.wet)
                    }
                }
            }
            AxisMarks(position: .trailing, values: axis.tickPositions) { value in
                AxisValueLabel {
                    if let t = value.as(Int.self) { Text("\(t)°").foregroundStyle(Self.warm) }
                }
            }
        }
        .overlay(alignment: .topLeading) { legend(showsHumidity: true) }
        .accessibilityLabel("Temperatur- und Feuchteverlauf")
    }

    @ChartContentBuilder
    private func temperatureLine(_ color: Color) -> some ChartContent {
        ForEach(measured, id: \.at) { point in
            LineMark(
                x: .value("Zeit", point.at),
                y: .value("Wert", point.temperature),
                series: .value("Reihe", "Temperatur"))
            .interpolationMethod(.monotone)
            .foregroundStyle(color)
            .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round))
        }
    }

    /// The target as a dashed line; the legend names it (a label on the line would sit under the curves).
    private var targetLine: some ChartContent {
        RuleMark(y: .value("Ziel", detail.summary.target))
            .foregroundStyle(.white.opacity(0.7))
            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
    }

    private var timeAxis: some AxisContent {
        AxisMarks(values: .automatic(desiredCount: 4)) {
            AxisGridLine()
            AxisValueLabel(format: Date.FormatStyle(locale: Locale(identifier: "de_DE"))
                .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
    }

    private func legend(showsHumidity: Bool) -> some View {
        HStack(spacing: 12) {
            if showsHumidity {
                Label("Feuchte", systemImage: "drop.fill").foregroundStyle(Self.wet)
                Label("Temperatur", systemImage: "thermometer.medium").foregroundStyle(Self.warm)
            }
            Text("┄ Ziel \(detail.summary.target)°").foregroundStyle(.secondary)
        }
        .font(.caption)
        .labelStyle(.titleAndIcon)
        .padding(.leading, showsHumidity ? 36 : 8)
    }
}

#Preview("Sauna") {
    SessionChart(detail: PreviewData.sessionDetail)
        .frame(height: 280)
        .padding()
        .background(ModeTheme(.sauna).background)
}

#Preview("Sanarium") {
    SessionChart(detail: PreviewData.sanariumDetail)
        .frame(height: 280)
        .padding()
        .background(ModeTheme(.sanarium).background)
}
