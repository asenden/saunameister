import SaunaKit
import SwiftUI
import WidgetKit

struct SmallWidgetView: View {
    let entry: SaunaEntry

    var body: some View {
        let state = entry.state
        VStack(alignment: .leading, spacing: 4) {
            switch state.base {
            case .notPaired, .noData:
                EmptyStateText(state: state)
            case let .running(_, _, mode, fraction, readiness, _):
                ZStack {
                    Circle().stroke(.white.opacity(0.15), lineWidth: 8)
                    Circle().trim(from: 0, to: fraction)
                        .stroke(
                            AngularGradient(colors: ModeTheme(mode).arc, center: .center),
                            style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(state.tempText).font(.title2.bold().monospacedDigit())
                }
                .padding(2)
                Text(readiness ?? "").font(.caption).lineLimit(1).minimumScaleFactor(0.7)
            case .off:
                Text(state.tempText).font(.largeTitle.bold().monospacedDigit())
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
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .containerBackground(for: .widget) { widgetBackground(state) }
    }
}

struct SmallWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SaunaSmall", provider: StatusProvider()) { entry in
            SmallWidgetView(entry: entry)
        }
        .configurationDisplayName("Sauna")
        .description("Temperatur und Status der Sauna.")
        .supportedFamilies([.systemSmall])
    }
}

#Preview(as: .systemSmall) {
    SmallWidget()
} timeline: {
    SaunaEntry.sampleRunning
    SaunaEntry.sampleOff
    SaunaEntry.sampleStale
    SaunaEntry.sampleNotPaired
    SaunaEntry.sampleNoData
}
