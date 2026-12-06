import SaunaKit
import SwiftUI

/// One session: the whole temperature curve with the target line.
struct SessionDetailView: View {
    let model: HistoryModel
    let sessionID: Int
    @State private var detail: SessionDetail?
    @State private var loaded = false

    var body: some View {
        ScrollView {
            if let detail {
                VStack(alignment: .leading, spacing: 20) {
                    SessionChart(detail: detail)
                        .frame(height: 280)
                        .padding(16)
                        .glassEffect(.regular, in: .rect(cornerRadius: 24))
                    facts(detail)
                }
                .padding(20)
            } else if loaded {
                ContentUnavailableView(
                    "Nicht verfügbar", systemImage: "exclamationmark.triangle",
                    description: Text(model.error ?? "Der Saunagang konnte nicht geladen werden."))
            } else {
                ProgressView().padding(.top, 80)
            }
        }
        .background(ModeTheme(detail?.mode).background)
        .navigationTitle(detail.map { $0.mode.displayName } ?? "Saunagang")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            detail = await model.detail(id: sessionID)
            loaded = true
        }
    }

    private func facts(_ detail: SessionDetail) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 10) {
            GridRow {
                Text("Beginn").foregroundStyle(.secondary)
                Text(detail.summary.startedAt.formatted(
                    Date.FormatStyle(locale: Locale(identifier: "de_DE")).day().month(.wide).year().hour().minute()))
            }
            GridRow {
                Text("Aufheizdauer").foregroundStyle(.secondary)
                Text(detail.heatupMinutes.map { "\($0) min" } ?? "–")
            }
            GridRow {
                Text("Höchsttemperatur").foregroundStyle(.secondary)
                Text(detail.maxTemperature.map { "\($0) °C" } ?? "–")
            }
            GridRow {
                Text("Ziel").foregroundStyle(.secondary)
                Text("\(detail.summary.target) °C")
            }
        }
        .font(.subheadline)
    }
}

#Preview {
    NavigationStack {
        SessionDetailView(model: PreviewData.session(.off).history, sessionID: 12)
    }
}
