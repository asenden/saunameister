import SaunaKit
import SwiftUI

/// Three glass tiles: remaining/bathing time (tap = change), light and sunset (tap = on/off,
/// long press = brightness 1–10). The bathing time is only written when the user confirms the sheet.
struct ControlTiles: View {
    let model: SaunaModel
    let accent: Color

    private enum Editor: Identifiable {
        case bathingTime(BathingTime)
        case brightness(LightKind, LightState)

        var id: String {
            switch self {
            case .bathingTime: "bathing"
            case .brightness(let which, _): which.rawValue
            }
        }
    }

    @State private var editor: Editor?

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                timeTile
                lightTile(.main, title: "Licht", symbol: "lightbulb")
                lightTile(.sunset, title: "Sunset", symbol: "sun.horizon")
            }
        }
        .disabled(model.status == nil)
        .sheet(item: $editor) { editor in
            switch editor {
            case .bathingTime(let current):
                BathingTimeSheet(current: current) { set, hours, minutes in
                    Task { await model.setBathingTime(set: set, hours: hours, minutes: minutes) }
                }
            case .brightness(let which, let state):
                BrightnessSheet(title: which == .main ? "Licht" : "Sunset", initial: state.brightness, accent: accent) {
                    value in Task { await model.setBrightness(which, value) }
                }
            }
        }
    }

    // MARK: tiles

    private var timeTile: some View {
        let status = model.status
        let remaining = status?.remainingMinutes
        let bathing = status?.bathingTime
        let value = remaining.map(Self.duration) ?? bathing.map { Self.duration($0.hours * 60 + $0.minutes) } ?? "–"
        return Tile(
            title: remaining != nil ? "Restzeit" : "Badezeit", value: value,
            symbol: "timer", isOn: remaining != nil, accent: accent
        )
        .onTapGesture {
            if let bathing { editor = .bathingTime(bathing) }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Badezeit ändern")
    }

    private func lightTile(_ which: LightKind, title: String, symbol: String) -> some View {
        let state = model.status.map { which == .main ? $0.light : $0.sunset }
        let value = state.map { $0.on ? "An · \($0.brightness)" : "Aus" } ?? "–"
        return Tile(
            title: title, value: value,
            symbol: state?.on == true ? symbol + ".fill" : symbol, isOn: state?.on == true, accent: accent
        )
        .onTapGesture { Task { await model.toggleLight(which) } }
        .onLongPressGesture {
            if let state { editor = .brightness(which, state) }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Ein- oder ausschalten")
        .accessibilityAction(named: "Helligkeit") {
            if let state { editor = .brightness(which, state) }
        }
    }

    /// 135 → "2:15 h"
    static func duration(_ minutes: Int) -> String {
        let m = max(0, minutes)
        return "\(m / 60):" + String(format: "%02d", m % 60) + " h"
    }
}

private struct Tile: View {
    let title: String
    let value: String
    let symbol: String
    let isOn: Bool
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(isOn ? accent : .secondary)
                .frame(height: 26)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .contentShape(.rect(cornerRadius: 22))
        .glassEffect(isOn ? .regular.tint(accent.opacity(0.3)).interactive() : .regular.interactive(),
                     in: .rect(cornerRadius: 22))
        .accessibilityElement(children: .combine)
    }
}

/// Hour and minute picker for the bathing time stored at Klafs.
private struct BathingTimeSheet: View {
    let onConfirm: (Bool, Int, Int) -> Void
    @State private var isSet: Bool
    @State private var hours: Int
    @State private var minutes: Int
    @Environment(\.dismiss) private var dismiss

    init(current: BathingTime, onConfirm: @escaping (Bool, Int, Int) -> Void) {
        self.onConfirm = onConfirm
        _isSet = State(initialValue: current.set)
        _hours = State(initialValue: min(max(current.hours, 0), 12))
        _minutes = State(initialValue: min(max(current.minutes, 0), 59))
    }

    var body: some View {
        NavigationStack {
            Form {
                Toggle("Badezeit begrenzen", isOn: $isSet)
                HStack(spacing: 0) {
                    Picker("Stunden", selection: $hours) {
                        ForEach(0...12, id: \.self) { Text("\($0) h").tag($0) }
                    }
                    Picker("Minuten", selection: $minutes) {
                        ForEach(0...59, id: \.self) { Text("\($0) min").tag($0) }
                    }
                }
                .pickerStyle(.wheel)
                .frame(height: 160)
            }
            .navigationTitle("Badezeit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Übernehmen") {
                        onConfirm(isSet, hours, minutes)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// Brightness 1–10 of the light or the sunset; sent when the slider is released.
private struct BrightnessSheet: View {
    let title: String
    let accent: Color
    let onSet: (Int) -> Void
    @State private var value: Double
    @Environment(\.dismiss) private var dismiss

    init(title: String, initial: Int, accent: Color, onSet: @escaping (Int) -> Void) {
        self.title = title
        self.accent = accent
        self.onSet = onSet
        _value = State(initialValue: Double(min(max(initial, 1), 10)))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("Helligkeit \(Int(value))")
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                Slider(value: $value, in: 1...10, step: 1) {
                    Text("Helligkeit")
                } minimumValueLabel: {
                    Image(systemName: "sun.min")
                } maximumValueLabel: {
                    Image(systemName: "sun.max.fill")
                } onEditingChanged: { editing in
                    if !editing { onSet(Int(value)) }
                }
                .tint(accent)
            }
            .padding(24)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
        .presentationDetents([.height(220)])
    }
}

#Preview {
    ControlTiles(model: PreviewData.session(.ready).sauna, accent: ModeTheme(.sauna).accent)
        .padding()
        .background(ModeTheme(.sauna).background)
}
