import Charts
import SaunaKit
import SwiftUI
import WidgetKit

struct MediumWidgetView: View {
    let entry: SaunaEntry

    var body: some View {
        let state = entry.state
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                switch state.base {
                case .notPaired, .noData:
                    EmptyStateText(state: state)
                case let .running(_, target, mode, _, readiness, _):
                    Text(mode.displayName).font(.caption).foregroundStyle(.secondary)
                    Text(state.tempText).font(.system(size: 44, weight: .bold).monospacedDigit())
                    Text("Ziel \(target)°").font(.caption)
                    Text(readiness ?? "").font(.caption).lineLimit(1)
                case let .off(_, _, mode):
                    Text(mode.displayName).font(.caption).foregroundStyle(.secondary)
                    Text(state.tempText).font(.system(size: 44, weight: .bold).monospacedDigit())
                    Text(state.offLine ?? "").font(.caption)
                    Spacer(minLength: 0)
                    Link(destination: URL(string: "saunabridge://start")!) {
                        Text("Starten").font(.caption.bold())
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(.white.opacity(0.2), in: Capsule())
                    }
                case .stale:
                    EmptyView()
                }
                if let line = state.staleLine { Text(line).font(.caption2).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if case let .running(_, target, mode, _, _, curve) = state.base, curve.count > 1 {
                Chart {
                    ForEach(Array(curve.enumerated()), id: \.offset) { index, value in
                        LineMark(x: .value("Zeit", index), y: .value("Temperatur", value))
                            .foregroundStyle(ModeTheme(mode).accent)
                            .interpolationMethod(.catmullRom)
                    }
                    RuleMark(y: .value("Ziel", target))
                        .foregroundStyle(.white.opacity(0.3))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .frame(maxWidth: .infinity)
            }
        }
        .foregroundStyle(.white)
        .containerBackground(for: .widget) { widgetBackground(state) }
    }
}

struct MediumWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SaunaMedium", provider: StatusProvider()) { entry in
            MediumWidgetView(entry: entry)
        }
        .configurationDisplayName("Sauna mit Verlauf")
        .description("Temperatur, Ziel und Aufheizkurve.")
        .supportedFamilies([.systemMedium])
    }
}

#Preview(as: .systemMedium) {
    MediumWidget()
} timeline: {
    SaunaEntry.sampleRunning
    SaunaEntry.sampleOff
    SaunaEntry.sampleStale
    SaunaEntry.sampleNotPaired
    SaunaEntry.sampleNoData
}
