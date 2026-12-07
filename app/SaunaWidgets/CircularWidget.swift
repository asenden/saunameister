import SaunaKit
import SwiftUI
import WidgetKit

struct CircularWidgetView: View {
    let entry: SaunaEntry

    var body: some View {
        let state = entry.state
        Group {
            switch state.base {
            case let .running(_, _, _, fraction, _, _):
                Gauge(value: fraction) { Image(systemName: "flame") } currentValueLabel: {
                    Text(state.tempText)
                }
            case .off:
                Gauge(value: 0) { Image(systemName: "flame") } currentValueLabel: {
                    Text(state.tempText)
                }
            default:
                Image(systemName: state == .notPaired ? "link.badge.plus" : "questionmark")
            }
        }
        .gaugeStyle(.accessoryCircular)
        .containerBackground(for: .widget) { Color.clear }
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
