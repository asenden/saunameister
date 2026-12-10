import SaunaKit
import SwiftUI

/// Notification kinds on/off for this device.
struct NotificationPrefsView: View {
    let model: SettingsModel

    var body: some View {
        Form {
            Section {
                ForEach(SettingsModel.prefTitles, id: \.key) { pref in
                    Toggle(pref.title, isOn: Binding(
                        get: { model.prefs[pref.key] ?? true },
                        set: { value in Task { await model.setPref(pref.key, value) } }))
                }
            } footer: {
                if let error = model.error {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text("Gilt nur für dieses Gerät. „WLAN-Modul offline“ meldet einen Ausfall während eines Saunagangs, „Sauna 15 min offline“ einen längeren Ausfall, während die Sauna aus ist.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(ModeTheme(nil).background)
        .navigationTitle("Mitteilungen")
    }
}

#Preview {
    NavigationStack {
        NotificationPrefsView(model: PreviewData.session(.off).settings)
    }
}
