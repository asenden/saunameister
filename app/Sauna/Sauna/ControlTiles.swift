import SaunaKit
import SwiftUI

/// Three glass tiles: remaining/bathing time, light and sunset. A tap opens a sheet: the bathing
/// time is only written when the user confirms it, a light switch or brightness is sent at once.
struct ControlTiles: View {
    let model: SaunaModel
    let accent: Color

    private enum Editor: Identifiable {
        case bathingTime(BathingTime)
        case light(LightKind)

        var id: String {
            switch self {
            case .bathingTime: "bathing"
            case .light(let which): which.rawValue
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
            case .light(let which):
                LightSheet(model: model, which: which, accent: accent)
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
        let state = model.lightState(which)
        let value = state.map { $0.on ? "An · \($0.brightness)" : "Aus" } ?? "–"
        return Tile(
            title: title, value: value,
            symbol: state?.on == true ? symbol + ".fill" : symbol, isOn: state?.on == true, accent: accent
        )
        .onTapGesture {
            if state != nil { editor = .light(which) }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Ein- und ausschalten, Helligkeit einstellen")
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

/// On/off and brightness 1–10 of the light or the sunset. Both are sent at once (the brightness
/// when the slider is released); the sheet follows the sauna's answer and says when one failed.
private struct LightSheet: View {
    let model: SaunaModel
    let which: LightKind
    let accent: Color
    @State private var brightness: Double
    @State private var wantedOn: Bool?
    @State private var sending = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    init(model: SaunaModel, which: LightKind, accent: Color) {
        self.model = model
        self.which = which
        self.accent = accent
        _brightness = State(initialValue: Double(min(max(model.lightState(which)?.brightness ?? 5, 1), 10)))
    }

    private var title: String { which == .main ? "Licht" : "Sunset" }
    private var isOn: Bool { wantedOn ?? model.lightState(which)?.on ?? false }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 22) {
                Toggle(isOn: Binding(get: { isOn }, set: { on in
                    wantedOn = on
                    run { await model.setLight(which, on: on) }
                })) {
                    Label(isOn ? "Eingeschaltet" : "Ausgeschaltet",
                          systemImage: which == .main ? (isOn ? "lightbulb.fill" : "lightbulb")
                                                      : (isOn ? "sun.horizon.fill" : "sun.horizon"))
                        .font(.headline)
                }
                .tint(accent)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Helligkeit \(Int(brightness))")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                    Slider(value: $brightness, in: 1...10, step: 1) {
                        Text("Helligkeit")
                    } minimumValueLabel: {
                        Image(systemName: "sun.min")
                    } maximumValueLabel: {
                        Image(systemName: "sun.max.fill")
                    } onEditingChanged: { editing in
                        if !editing { run { await model.setBrightness(which, Int(brightness)) } }
                    }
                    .tint(accent)
                }
                .disabled(!isOn)
                .opacity(isOn ? 1 : 0.4)

                Group {
                    if sending {
                        Label("Wird an die Sauna gesendet …", systemImage: "arrow.up.circle")
                            .foregroundStyle(.secondary)
                    } else if let failure {
                        Label(failure, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
                .font(.footnote)
                .frame(minHeight: 20, alignment: .top)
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
        .presentationDetents([.height(300)])
    }

    /// Sends one command; afterwards the switch shows what the sauna reported again.
    private func run(_ command: @escaping () async -> Void) {
        Task {
            sending = true
            failure = nil
            await command()
            sending = false
            wantedOn = nil
            failure = model.error
        }
    }
}

#Preview {
    ControlTiles(model: PreviewData.session(.ready).sauna, accent: ModeTheme(.sauna).accent)
        .padding()
        .background(ModeTheme(.sauna).background)
}
