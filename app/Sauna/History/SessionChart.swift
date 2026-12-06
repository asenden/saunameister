import Charts
import SaunaKit
import SwiftUI

/// Temperature curve of a session (`LineMark`) with the target as a dashed `RuleMark`.
struct SessionChart: View {
    let detail: SessionDetail

    private var measured: [(at: Date, temperature: Int)] {
        detail.points.compactMap { point in point.temperature.map { (point.at, $0) } }
    }

    var body: some View {
        let theme = ModeTheme(detail.mode)
        Chart {
            ForEach(measured, id: \.at) { point in
                LineMark(
                    x: .value("Zeit", point.at),
                    y: .value("Temperatur", point.temperature))
                .interpolationMethod(.monotone)
                .foregroundStyle(theme.accent)
                .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round))
            }
            RuleMark(y: .value("Ziel", detail.summary.target))
                .foregroundStyle(.white.opacity(0.7))
                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                .annotation(position: .top, alignment: .trailing) {
                    Text("Ziel \(detail.summary.target)°")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) {
                AxisGridLine()
                AxisValueLabel(format: Date.FormatStyle(locale: Locale(identifier: "de_DE"))
                    .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
            }
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel { if let t = value.as(Int.self) { Text("\(t)°") } }
            }
        }
        .accessibilityLabel("Temperaturverlauf")
    }
}

#Preview {
    SessionChart(detail: PreviewData.sessionDetail)
        .frame(height: 280)
        .padding()
        .background(ModeTheme(.sauna).background)
}
