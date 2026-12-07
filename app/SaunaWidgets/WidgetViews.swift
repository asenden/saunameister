import SaunaKit
import SwiftUI

extension WidgetEntryState {
    var theme: ModeTheme { ModeTheme(mode) }

    var tempText: String {
        switch base {
        case let .off(temp, _, _), let .running(temp, _, _, _, _, _): temp.map { "\($0)°" } ?? "–°"
        default: "–°"
        }
    }

    var offLine: String? {
        if case let .off(_, target, _) = base { return "Aus · Ziel \(target)°" }
        return nil
    }
}

/// Gradient background shared by the home screen widgets.
func widgetBackground(_ state: WidgetEntryState) -> some View {
    LinearGradient(
        colors: [state.theme.arc[1].opacity(0.55), Color.black], startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// "Nicht gekoppelt" / "Keine Daten" placeholder text.
struct EmptyStateText: View {
    let state: WidgetEntryState
    var body: some View {
        switch state {
        case .notPaired: Text("Nicht gekoppelt").font(.headline)
        default: Text("Keine Daten").font(.headline)
        }
    }
}
