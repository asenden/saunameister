import ActivityKit
import SaunaKit
import SwiftUI
import WidgetKit

/// The Live Activity the bridge starts (push-to-start), updates and ends.
struct SaunaLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SaunaActivityAttributes.self) { context in
            LockScreenView(values: LiveValues(content: context.state, isStale: context.isStale))
                .environment(\.colorScheme, .dark)
                .activityBackgroundTint(Color.black.opacity(0.6))
                .activitySystemActionForegroundColor(ModeTheme(context.state.mode).accent)
        } dynamicIsland: { context in
            let values = LiveValues(content: context.state, isStale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ExpandedLeadingView(values: values)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    StopButton()
                }
                DynamicIslandExpandedRegion(.center) {
                    ExpandedCenterView(values: values)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ExpandedBottomView(values: values)
                }
            } compactLeading: {
                CompactLeadingView(values: values)
            } compactTrailing: {
                CompactTrailingView(values: values)
            } minimal: {
                MinimalRingView(values: values)
            }
            .keylineTint(values.accent)
        }
    }
}

// MARK: previews

extension SaunaActivityAttributes {
    static let preview = SaunaActivityAttributes(name: "Sauna")
}

extension SaunaActivityContent {
    static let previewHeating = SaunaActivityContent(
        mode: .sauna, state: .heating, currentTemperature: 62, targetTemperature: 85,
        remainingMinutes: 150, forecastReadyAt: Int(Date.now.addingTimeInterval(18 * 60).timeIntervalSince1970),
        recent: [21, 24, 28, 33, 38, 43, 47, 51, 55, 58, 60, 62])

    static let previewReady = SaunaActivityContent(
        mode: .sauna, state: .ready, currentTemperature: 85, targetTemperature: 85,
        remainingMinutes: 95, readySince: Int(Date.now.addingTimeInterval(-12 * 60).timeIntervalSince1970),
        recent: [21, 28, 38, 47, 55, 62, 68, 74, 79, 83, 85, 85])

    static let previewSanarium = SaunaActivityContent(
        mode: .sanarium, state: .heating, currentTemperature: nil, targetTemperature: 60,
        humidity: 6, recent: [])
}

#Preview("Sperrbildschirm", as: .content, using: SaunaActivityAttributes.preview) {
    SaunaLiveActivity()
} contentStates: {
    SaunaActivityContent.previewHeating
    SaunaActivityContent.previewReady
    SaunaActivityContent.previewSanarium
}

#Preview("Kompakt", as: .dynamicIsland(.compact), using: SaunaActivityAttributes.preview) {
    SaunaLiveActivity()
} contentStates: {
    SaunaActivityContent.previewHeating
    SaunaActivityContent.previewSanarium
}

#Preview("Erweitert", as: .dynamicIsland(.expanded), using: SaunaActivityAttributes.preview) {
    SaunaLiveActivity()
} contentStates: {
    SaunaActivityContent.previewHeating
    SaunaActivityContent.previewReady
    SaunaActivityContent.previewSanarium
}

#Preview("Minimal", as: .dynamicIsland(.minimal), using: SaunaActivityAttributes.preview) {
    SaunaLiveActivity()
} contentStates: {
    SaunaActivityContent.previewHeating
    SaunaActivityContent.previewReady
}
