import SaunaKit
import SwiftUI

/// "Verlauf": past sessions (date, mode, heat-up time, maximum temperature), newest first.
struct HistoryScreen: View {
    let model: HistoryModel
    let mode: Mode?
    @State private var path = Self.initialPath

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let error = model.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .listRowBackground(Color.clear)
                }
                ForEach(model.sessions) { session in
                    NavigationLink(value: session.id) {
                        HistoryRow(session: session)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(ModeTheme(mode).background)
            .overlay {
                if model.sessions.isEmpty && !model.isLoading && model.error == nil {
                    ContentUnavailableView(
                        "Noch keine Saunagänge", systemImage: "clock.arrow.circlepath",
                        description: Text("Der Verlauf beginnt mit dem ersten Saunagang nach Inbetriebnahme des Dienstes."))
                }
            }
            .navigationTitle("Verlauf")
            .navigationDestination(for: Int.self) { id in
                SessionDetailView(model: model, sessionID: id)
            }
            .refreshable { await model.load() }
            .task { await model.load() }
        }
    }

    /// DEBUG only: `-demo-session <id>` opens that session right away (layout checks in the simulator).
    private static var initialPath: [Int] {
        #if DEBUG
        let id = UserDefaults.standard.integer(forKey: "demo-session")
        if id > 0 { return [id] }
        #endif
        return []
    }
}

private struct HistoryRow: View {
    let session: SessionSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(session.startedAt.formatted(
                    Date.FormatStyle(locale: Locale(identifier: "de_DE")).weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                    .font(.headline)
                Spacer()
                Text(session.mode.displayName)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ModeTheme(session.mode).accent)
            }
            HStack(spacing: 16) {
                Label(session.heatupMinutes.map { "\($0) min" } ?? "–", systemImage: "arrow.up.right")
                Label(session.maxTemperature.map { "max \($0)°" } ?? "–", systemImage: "thermometer.high")
                Label("Ziel \(session.target)°", systemImage: "target")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .labelStyle(.titleAndIcon)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    HistoryScreen(model: PreviewData.session(.off).history, mode: .sauna)
}
