import AppIntents
import Charts
import SaunaKit
import SwiftUI
import WidgetKit

/// Display values of one content state, shared by every Live Activity presentation.
/// `isStale`: the bridge's stale-date passed without an update, so the values are greyed.
struct LiveValues {
    let content: SaunaActivityContent
    let isStale: Bool

    var accent: Color { isStale ? .secondary : ModeTheme(content.mode).accent }
    var valueStyle: Color { isStale ? .secondary : .primary }
    var current: String { content.currentTemperature.map { "\($0)°" } ?? "–" }
    var target: String { "\(content.targetTemperature)°" }
    var fraction: Double { StatusPresenter.heatFraction(content) }
    var title: String { StatusPresenter.liveLines(content, now: .now).title }
    var remaining: String? { StatusPresenter.remainingLine(minutes: content.remainingMinutes) }

    /// Forecast or remaining time under the title; "Werte veraltet" wins when stale.
    var statusLine: String? {
        isStale ? "Werte veraltet" : StatusPresenter.liveLines(content, now: .now).detail
    }

    /// Humidity, like the app: only for the Sanarium.
    var humidity: String? {
        guard content.mode == .sanarium else { return nil }
        return content.humidity.map { "💧 \($0) %" }
    }
}

// MARK: Dynamic Island

struct CompactLeadingView: View {
    let values: LiveValues

    var body: some View {
        Image(systemName: "flame.fill")
            .foregroundStyle(values.accent)
    }
}

struct CompactTrailingView: View {
    let values: LiveValues

    var body: some View {
        Text(values.current)
            .monospacedDigit()
            .foregroundStyle(values.valueStyle)
    }
}

struct MinimalRingView: View {
    let values: LiveValues

    var body: some View {
        ZStack {
            Circle().stroke(values.accent.opacity(0.3), lineWidth: 3)
            Circle()
                .trim(from: 0, to: values.fraction)
                .stroke(values.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(2)
    }
}

struct ExpandedLeadingView: View {
    let values: LiveValues

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(values.current)
                .font(.system(size: 34, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(values.valueStyle)
            Text("Ziel \(values.target)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct ExpandedCenterView: View {
    let values: LiveValues

    var body: some View {
        VStack(spacing: 2) {
            Label(values.title, systemImage: "flame.fill")
                .font(.subheadline.weight(.semibold))
                .labelStyle(TintedIconLabelStyle(tint: values.accent))
                .lineLimit(1)
            if let line = values.statusLine {
                Text(line)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// "Stoppen" is never disabled, not even with stale values: stopping needs only the token.
struct StopButton: View {
    var body: some View {
        Button(intent: StopSaunaIntent()) {
            Label("Stoppen", systemImage: "stop.fill")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.borderedProminent)
        .tint(.red)
    }
}

struct ExpandedBottomView: View {
    let values: LiveValues

    var body: some View {
        VStack(spacing: 6) {
            ProgressView(value: values.fraction)
                .tint(values.accent)
            HStack {
                if let humidity = values.humidity {
                    Text(humidity)
                }
                Spacer()
                // In the ready state the remaining time is already the status line.
                if let remaining = values.remaining, remaining != values.statusLine {
                    Text(remaining)
                }
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(values.valueStyle)
        }
    }
}

// MARK: Lock screen

struct LockScreenView: View {
    let values: LiveValues

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Label(values.title, systemImage: "flame.fill")
                        .font(.subheadline.weight(.semibold))
                        .labelStyle(TintedIconLabelStyle(tint: values.accent))
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(values.current)
                            .font(.system(size: 40, weight: .semibold, design: .rounded))
                            .foregroundStyle(values.valueStyle)
                        Text("/ \(values.target)")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .monospacedDigit()
                    if let line = values.statusLine {
                        Text(line)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                MiniCurve(content: values.content, color: values.accent)
                    .frame(width: 130, height: 64)
            }
            ProgressView(value: values.fraction)
                .tint(values.accent)
        }
        .padding(16)
    }
}

/// The session so far (`recent`, oldest first) as a line; while a forecast exists, a dashed
/// segment from the last value up to the target. `recent` has no times, so the forecast
/// segment's length is only a hint.
struct MiniCurve: View {
    let content: SaunaActivityContent
    let color: Color

    private var points: [(index: Int, temperature: Int)] {
        content.recent.enumerated().map { ($0.offset, $0.element) }
    }

    /// End of the dashed segment, nil without a forecast or once the target is reached.
    private var forecastEnd: Int? {
        guard content.forecastReadyAt != nil, let last = content.recent.last,
              last < content.targetTemperature else { return nil }
        return content.recent.count - 1 + max(2, content.recent.count / 3)
    }

    private var temperatureDomain: ClosedRange<Int> {
        let values = content.recent + [content.targetTemperature]
        return (values.min() ?? 0) - 2...(values.max() ?? 100) + 2
    }

    var body: some View {
        if content.recent.count >= 2 {
            Chart {
                ForEach(points, id: \.index) { point in
                    LineMark(
                        x: .value("Messung", point.index),
                        y: .value("Temperatur", point.temperature),
                        series: .value("Reihe", "Verlauf"))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .interpolationMethod(.monotone)
                }
                if let forecastEnd, let last = content.recent.last {
                    ForEach([(content.recent.count - 1, last), (forecastEnd, content.targetTemperature)], id: \.0) { x, y in
                        LineMark(
                            x: .value("Messung", x),
                            y: .value("Temperatur", y),
                            series: .value("Reihe", "Prognose"))
                            .foregroundStyle(color.opacity(0.7))
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, dash: [3, 4]))
                    }
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartLegend(.hidden)
            .chartXScale(domain: 0...(forecastEnd ?? content.recent.count - 1))
            .chartYScale(domain: temperatureDomain)
        }
    }
}

/// Icon in the mode colour, text in the regular colour.
struct TintedIconLabelStyle: LabelStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}

#Preview("Sperrbildschirm · veraltet") {
    LockScreenView(values: LiveValues(content: .previewHeating, isStale: true))
        .background(.black)
        .environment(\.colorScheme, .dark)
}
