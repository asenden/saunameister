import SaunaKit
import SwiftUI
import UIKit

/// "Mehr": connection, devices, Face ID set-up, notifications and the safety note.
struct MoreScreen: View {
    let session: AppSession
    let onRepair: () -> Void

    @State private var askingPin = false
    @State private var pin = ""
    @State private var passkeyAdded = false

    private var settings: SettingsModel { session.settings }

    var body: some View {
        NavigationStack {
            Form {
                Section("Verbindung") {
                    LabeledContent("Adresse", value: session.host)
                    LabeledContent("Status", value: connectionText)
                    Button("Neu koppeln", systemImage: "qrcode.viewfinder", action: onRepair)
                }
                Section {
                    NavigationLink {
                        DevicesView(model: settings)
                    } label: {
                        Label("Geräte", systemImage: "iphone.gen3")
                    }
                    Button {
                        pin = ""
                        askingPin = true
                    } label: {
                        Label("Face ID einrichten", systemImage: "faceid")
                    }
                    .disabled(settings.isLoading)
                    NavigationLink {
                        NotificationPrefsView(model: settings)
                    } label: {
                        Label("Mitteilungen", systemImage: "bell.badge")
                    }
                } footer: {
                    if let error = settings.error {
                        Text(error).foregroundStyle(.red)
                    }
                }
                Section("Sicherheit") {
                    Text("Die Sauna startet nur nach Face ID oder PIN. Stoppen geht immer. Fernstart setzt die Sicherheitseinrichtung der Sauna voraus.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(ModeTheme(session.sauna.status?.mode).background)
            .navigationTitle("Mehr")
            .task { await settings.loadDevices() }
            .alert("Face ID einrichten", isPresented: $askingPin) {
                SecureField("PIN", text: $pin)
                    .keyboardType(.numberPad)
                Button("Abbrechen", role: .cancel) { pin = "" }
                Button("Weiter") { register() }
            } message: {
                Text("Zum Einrichten einmal die Sauna-PIN bestätigen.")
            }
            .alert("Face ID eingerichtet", isPresented: $passkeyAdded) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Die Sauna kann jetzt mit Face ID gestartet werden.")
            }
        }
    }

    private var connectionText: String {
        let sauna = session.sauna
        if let error = sauna.error { return error }
        if sauna.status == nil || sauna.isStale { return "Verbinde …" }
        return "Verbunden"
    }

    private func register() {
        let entered = pin
        pin = ""
        let me = settings.devices.first(where: \.isMe)
        let userName = me.map { "\($0.person) · \($0.name)" } ?? UIDevice.current.model
        Task {
            passkeyAdded = await settings.registerPasskey(pin: entered, userName: userName, passkeys: session.passkeys)
        }
    }
}

#Preview {
    MoreScreen(session: PreviewData.session(.off)) {}
}
