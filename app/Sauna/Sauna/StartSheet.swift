import SaunaKit
import SwiftUI

/// The guarded start: Face ID (passkey) first, the sauna PIN as fallback. Every flow begins with
/// `coordinator.start(at:)`; the PIN is only passed on, never kept beyond this sheet.
struct StartSheet: View {
    let request: StartRequest
    let model: SaunaModel
    @State private var coordinator: StartCoordinator
    @State private var scheduled: Bool
    @State private var startTime = StartSheet.defaultStartTime()
    @State private var pin = ""
    @State private var finished = false
    @FocusState private var pinFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(request: StartRequest, coordinator: StartCoordinator, model: SaunaModel) {
        self.request = request
        self.model = model
        _coordinator = State(initialValue: coordinator)
        _scheduled = State(initialValue: request.scheduled)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                content
            }
            .frame(maxWidth: .infinity)
            .padding(24)
            .navigationTitle("Sauna starten")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task {
            if request.autoStart { await begin() }
        }
        .onChange(of: coordinator.phase) { _, phase in
            switch phase {
            case .done(let status):
                finished = true
                model.accept(status)
                dismiss()
            case .needsPin:
                pinFocused = true
            default:
                break
            }
        }
        .onDisappear {
            pin = ""
            guard !finished else { return }
            coordinator.cancel()
            Task { await model.refresh() }   // a start may have gone through before the cancel
        }
    }

    @ViewBuilder
    private var content: some View {
        switch coordinator.phase {
        case .idle:
            setup
        case .authorizing:
            ProgressView("Bitte bestätigen …")
                .frame(maxHeight: .infinity)
        case .needsPin(let message):
            pinEntry(message)
        case .locked(let until):
            Label("Starten gesperrt bis \(Self.clock(until))", systemImage: "lock.fill")
                .font(.headline)
                .frame(maxHeight: .infinity)
            Button("Schließen") { dismiss() }
                .buttonStyle(.glass)
        case .done:
            ProgressView()
                .frame(maxHeight: .infinity)
        case .failed(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .frame(maxHeight: .infinity)
            Button("Erneut versuchen") { Task { await begin() } }
                .buttonStyle(.glassProminent)
        }
    }

    private var setup: some View {
        VStack(spacing: 20) {
            Toggle("Start um …", isOn: $scheduled.animation())
            if scheduled {
                DatePicker("Uhrzeit", selection: $startTime, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel)
                    .labelsHidden()
            }
            Spacer(minLength: 0)
            Button {
                Task { await begin() }
            } label: {
                Label(scheduled ? "Starten um \(Self.hhmm(startTime)) · Face ID" : "Starten · Face ID", systemImage: "faceid")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
        }
    }

    private func pinEntry(_ message: String?) -> some View {
        VStack(spacing: 16) {
            Text(message ?? "Bitte Sauna-PIN eingeben.")
                .font(.headline)
                .multilineTextAlignment(.center)
            SecureField("PIN", text: $pin)
                .keyboardType(.numberPad)
                .focused($pinFocused)
                .multilineTextAlignment(.center)
                .font(.title2.monospacedDigit())
                .padding(12)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
                .onChange(of: pin) { _, new in
                    let digits = String(new.filter { $0.isASCII && $0.isNumber }.prefix(8))
                    if digits != new { pin = digits }
                }
            Button {
                let entered = pin
                pin = ""
                Task { await coordinator.submitPin(entered) }
            } label: {
                Text("Mit PIN starten")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(!(4...8).contains(pin.count))
            Button("Erneut mit Face ID") { Task { await begin() } }
                .buttonStyle(.glass)
        }
    }

    /// A fresh start flow (new challenge), now or at the chosen time.
    private func begin() async {
        pin = ""
        await coordinator.start(at: scheduled ? Self.hhmm(startTime) : nil)
    }

    // MARK: time helpers

    /// "HH:MM" as the bridge expects it.
    static func hhmm(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    static func clock(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle(locale: Locale(identifier: "de_DE"))
                .hour(.twoDigits(amPM: .omitted))
                .minute(.twoDigits))
    }

    /// One hour ahead, rounded up to the next quarter hour.
    static func defaultStartTime(now: Date = .now) -> Date {
        let ahead = now.addingTimeInterval(3600)
        let quarter: TimeInterval = 15 * 60
        return Date(timeIntervalSinceReferenceDate: (ahead.timeIntervalSinceReferenceDate / quarter).rounded(.up) * quarter)
    }
}

#Preview("Jetzt") {
    let session = PreviewData.session(.off)
    StartSheet(request: StartRequest(), coordinator: session.makeStartCoordinator(), model: session.sauna)
}

#Preview("Start um …") {
    let session = PreviewData.session(.off)
    StartSheet(request: StartRequest(scheduled: true), coordinator: session.makeStartCoordinator(), model: session.sauna)
}

#Preview("PIN") {
    let session = PreviewData.session(.off)
    StartSheet(request: StartRequest(autoStart: true), coordinator: session.makeStartCoordinator(), model: session.sauna)
}
