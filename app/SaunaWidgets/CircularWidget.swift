import SaunaKit
import SwiftUI
import WidgetKit

struct CircularWidgetView: View {
    let entry: SaunaEntry

    var body: some View {
        let state = entry.state
        let isStale = state.staleLine != nil
        Group {
            switch state.base {
            case let .running(_, _, _, fraction, _, _):
                Gauge(value: fraction) { symbol(stale: isStale) } currentValueLabel: {
                    Text(state.tempText)
                }
            case .off:
                Gauge(value: 0) { symbol(stale: isStale) } currentValueLabel: {
                    Text(state.tempText)
                }
            default:
                Image(systemName: state == .notPaired ? "link.badge.plus" : "questionmark")
            }
        }
        .gaugeStyle(.accessoryCircular)
        // Old values: dimmed, clock instead of flame, and the age for VoiceOver.
        .opacity(isStale ? 0.5 : 1)
        .accessibilityValue(state.staleLine ?? "")
        .containerBackground(for: .widget) { Color.clear }
    }

    private func symbol(stale: Bool) -> Image {
        Image(systemName: stale ? "clock.badge.exclamationmark" : "flame")
    }
}

struct CircularWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SaunaCircular", provider: StatusProvider()) { entry in
            CircularWidgetView(entry: entry)
        }
        .configurationDisplayName("Sauna-Temperatur")
        .description("Temperatur auf dem Sperrbildschirm.")
        .supportedFamilies([.accessoryCircular])
    }
}

#Preview(as: .accessoryCircular) {
    CircularWidget()
} timeline: {
    SaunaEntry.sampleRunning
    SaunaEntry.sampleOff
    SaunaEntry.sampleStale
    SaunaEntry.sampleNotPaired
    SaunaEntry.sampleNoData
}
