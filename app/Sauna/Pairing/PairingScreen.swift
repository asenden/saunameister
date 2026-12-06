import SaunaKit
import SwiftUI
import UIKit
import VisionKit

/// Pairs this device with the bridge: scan the QR code of a paired device (or enter its code),
/// name person and device, then `POST /pair` and keep the token in the Keychain.
struct PairingScreen: View {
    let environment: AppEnvironment
    let isSheet: Bool

    @State private var code = ""
    @State private var host = AppEnvironment.defaultHost
    @State private var person = ""
    @State private var deviceName = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    @State private var scanning = false
    @State private var busy = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    private var scannerAvailable: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    private var canPair: Bool {
        !busy && !trimmed(code).isEmpty && !trimmed(person).isEmpty && !trimmed(deviceName).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Auf einem bereits gekoppelten Gerät unter Mehr → Geräte → „Gerät hinzufügen“ einen Code anzeigen lassen.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("QR-Code scannen", systemImage: "qrcode.viewfinder") { scanning = true }
                        .disabled(!scannerAvailable)
                }
                Section("Kopplungscode") {
                    TextField("Code", text: $code)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                        .onChange(of: code) { _, new in
                            let upper = new.uppercased()
                            if upper != new { code = upper }
                        }
                    TextField("Adresse des Dienstes", text: $host)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section("Dieses Gerät") {
                    TextField("Person", text: $person)
                        .textContentType(.givenName)
                    TextField("Gerätename", text: $deviceName)
                }
                Section {
                    Button {
                        Task { await pair() }
                    } label: {
                        HStack {
                            Spacer()
                            if busy { ProgressView() } else { Text("Koppeln").font(.headline) }
                            Spacer()
                        }
                        .frame(minHeight: 30)
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(!canPair)
                    .listRowBackground(Color.clear)
                } footer: {
                    if let error {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(ModeTheme(nil).background)
            .navigationTitle("Koppeln")
            .toolbar {
                if isSheet {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Abbrechen") { dismiss() }
                    }
                }
            }
            .sheet(isPresented: $scanning) {
                QRScannerView { link in
                    scanning = false
                    fill(link)
                }
                .ignoresSafeArea()
            }
            .onChange(of: environment.pairingPrefill, initial: true) { _, link in
                if let link { fill(link) }
            }
        }
    }

    private func fill(_ link: PairingLink) {
        code = link.code
        host = link.host
        error = nil
    }

    private func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func pair() async {
        // Validate host and code exactly like a scanned link.
        var components = URLComponents()
        components.scheme = "saunabridge"
        components.host = "pair"
        components.queryItems = [
            URLQueryItem(name: "host", value: trimmed(host).lowercased()),
            URLQueryItem(name: "code", value: trimmed(code)),
        ]
        guard let url = components.url, let link = PairingLink.parse(url) else {
            error = "Adresse oder Code ungültig."
            return
        }
        busy = true
        defer { busy = false }
        do {
            let reply = try await environment.pair(link.baseURL, link.code, trimmed(deviceName), trimmed(person))
            try environment.completePairing(Credentials(deviceID: reply.deviceID, token: reply.token, host: link.host))
        } catch let failure as ClientError {
            error = Self.text(for: failure)
        } catch {
            self.error = "Schlüssel konnte nicht gespeichert werden."
        }
    }

    /// German texts only, never raw transport output.
    static func text(for failure: ClientError) -> String {
        switch failure {
        case .bridge(let e): e.detail
        case .unreachable: "Dienst nicht erreichbar"
        case .unauthorized: "Kopplung abgelehnt."
        case .decoding: "Unerwartete Antwort vom Dienst"
        }
    }
}

#Preview("Erstes Koppeln") {
    PairingScreen(environment: PreviewData.environment(paired: false), isSheet: false)
}

#Preview("Neu koppeln") {
    PairingScreen(environment: PreviewData.environment(paired: true), isSheet: true)
}
