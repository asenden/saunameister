import SaunaKit
import SwiftUI

/// All paired devices; swipe to remove one, "Gerät hinzufügen" shows a one-time pairing code.
struct DevicesView: View {
    let model: SettingsModel
    @State private var pairingCode: PairingCode?

    var body: some View {
        List {
            Section {
                ForEach(model.devices) { device in
                    row(device)
                        .swipeActions(edge: .trailing) {
                            Button("Entfernen", systemImage: "trash", role: .destructive) {
                                Task { await model.revoke(device) }
                            }
                        }
                }
            } footer: {
                if let error = model.error {
                    Text(error).foregroundStyle(.red)
                }
            }
            Section {
                Button("Gerät hinzufügen", systemImage: "plus.viewfinder") {
                    Task { pairingCode = await model.newPairingCode() }
                }
                .disabled(model.isLoading)
            }
        }
        .scrollContentBackground(.hidden)
        .background(ModeTheme(nil).background)
        .navigationTitle("Geräte")
        .refreshable { await model.loadDevices() }
        .task { await model.loadDevices() }
        .sheet(item: $pairingCode) { code in
            PairingCodeView(code: code)
        }
    }

    private func row(_ device: DeviceDTO) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(device.name).font(.headline)
                if device.isMe {
                    Text("Dieses Gerät")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .glassEffect(.regular, in: .capsule)
                }
            }
            Text(device.person).foregroundStyle(.secondary)
            Text(device.lastSeen.map {
                "Zuletzt " + $0.formatted(Date.FormatStyle(locale: Locale(identifier: "de_DE")).day().month(.abbreviated).hour().minute())
            } ?? "Noch nicht verbunden")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

extension PairingCode: @retroactive Identifiable {
    public var id: String { code }
}

#Preview {
    NavigationStack {
        DevicesView(model: PreviewData.session(.off).settings)
    }
}
