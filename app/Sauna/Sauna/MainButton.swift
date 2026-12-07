import SwiftUI

/// Off: "Starten · Face ID" plus "Start um …". Any other state (heating, ready, scheduled, offline,
/// unknown): red "Stoppen" – no confirmation, never disabled.
struct MainButton: View {
    let isOn: Bool
    let accent: Color
    let onStart: () -> Void
    let onStartLater: () -> Void
    let onStop: () -> Void

    var body: some View {
        if isOn {
            Button(action: onStop) {
                Label("Stoppen", systemImage: "stop.fill")
                    .font(.title3.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.glassProminent)
            .tint(.red)
            .controlSize(.large)
        } else {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button(action: onStart) {
                        Label("Starten · Face ID", systemImage: "faceid")
                            .font(.title3.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(accent)
                    Menu {
                        Button("Start um …", systemImage: "clock", action: onStartLater)
                    } label: {
                        Image(systemName: "clock")
                            .font(.title3.weight(.semibold))
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel("Start um …")
                }
                .controlSize(.large)
            }
        }
    }
}

#Preview {
    VStack(spacing: 24) {
        MainButton(isOn: false, accent: ModeTheme(.sauna).accent, onStart: {}, onStartLater: {}, onStop: {})
        MainButton(isOn: true, accent: ModeTheme(.sauna).accent, onStart: {}, onStartLater: {}, onStop: {})
    }
    .padding()
    .background(ModeTheme(.sauna).background)
}
