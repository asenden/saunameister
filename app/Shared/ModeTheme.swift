import SaunaKit
import SwiftUI

/// Colour world of a mode (spec §6.1): Sauna warm orange, Sanarium turquoise → orange, Infrarot red/magenta.
/// Glass itself always comes from the system; these colours only tint backgrounds and accents.
struct ModeTheme {
    let mode: Mode

    init(_ mode: Mode?) {
        self.mode = mode ?? .sauna
    }

    var accent: Color {
        switch mode {
        case .sauna: Color(red: 1.0, green: 0.56, blue: 0.18)
        case .sanarium: Color(red: 0.22, green: 0.82, blue: 0.80)
        case .infrared: Color(red: 0.96, green: 0.24, blue: 0.48)
        }
    }

    /// Colours along the thermostat arc, cold end first.
    var arc: [Color] {
        switch mode {
        case .sauna: [Color(red: 1.0, green: 0.78, blue: 0.30), Color(red: 1.0, green: 0.52, blue: 0.14), Color(red: 0.95, green: 0.30, blue: 0.10)]
        case .sanarium: [Color(red: 0.22, green: 0.82, blue: 0.80), Color(red: 0.55, green: 0.75, blue: 0.55), Color(red: 1.0, green: 0.56, blue: 0.18)]
        case .infrared: [Color(red: 0.96, green: 0.22, blue: 0.22), Color(red: 0.92, green: 0.20, blue: 0.55), Color(red: 0.78, green: 0.20, blue: 0.78)]
        }
    }

    private var glow: [Color] {
        switch mode {
        case .sauna: [Color(red: 0.42, green: 0.17, blue: 0.04), Color(red: 0.16, green: 0.07, blue: 0.03)]
        case .sanarium: [Color(red: 0.04, green: 0.30, blue: 0.32), Color(red: 0.30, green: 0.15, blue: 0.05)]
        case .infrared: [Color(red: 0.40, green: 0.04, blue: 0.14), Color(red: 0.22, green: 0.03, blue: 0.20)]
        }
    }

    /// Dark background with the mode's gradient, for full-screen use behind content.
    var background: some View {
        LinearGradient(colors: glow + [.black], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.6), value: mode)
    }
}

#Preview {
    HStack(spacing: 0) {
        ForEach(Mode.allCases, id: \.self) { mode in
            ModeTheme(mode).background
                .overlay { Text(mode.displayName).foregroundStyle(ModeTheme(mode).accent) }
        }
    }
}
