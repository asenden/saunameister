import SaunaKit
import SwiftUI

/// Pairing screen without credentials, otherwise the four tabs.
struct RootView: View {
    @Bindable var environment: AppEnvironment

    var body: some View {
        Group {
            if let session = environment.session {
                tabs(session)
                    .id(ObjectIdentifier(session))   // a new pairing starts with fresh screen state
                    .onChange(of: session.needsPairing, initial: true) { _, needsPairing in
                        if needsPairing { environment.unpair() }
                    }
                    .sheet(isPresented: $environment.showsPairingSheet, onDismiss: environment.clearPairingPrefill) {
                        PairingScreen(environment: environment, isSheet: true)
                    }
            } else {
                PairingScreen(environment: environment, isSheet: false)
            }
        }
        .preferredColorScheme(.dark)
        .environment(\.locale, Locale(identifier: "de_DE"))
        .onOpenURL { environment.handle($0) }
    }

    private func tabs(_ session: AppSession) -> some View {
        TabView(selection: $environment.selectedTab) {
            Tab("Sauna", systemImage: "flame", value: AppTab.sauna) {
                SaunaScreen(session: session, startRequest: $environment.startRequest)
            }
            Tab("Verlauf", systemImage: "clock.arrow.circlepath", value: AppTab.history) {
                HistoryScreen(model: session.history, mode: session.sauna.status?.mode)
            }
            Tab("Programme", systemImage: "list.bullet", value: AppTab.programs) {
                ProgramsScreen(model: session.programs, sauna: session.sauna) {
                    environment.selectedTab = .sauna
                }
            }
            Tab("Mehr", systemImage: "ellipsis", value: AppTab.more) {
                MoreScreen(session: session) { environment.showsPairingSheet = true }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tint(ModeTheme(session.sauna.status?.mode).accent)
    }
}

#Preview("Gekoppelt") {
    RootView(environment: PreviewData.environment(paired: true))
}

#Preview("Nicht gekoppelt") {
    RootView(environment: PreviewData.environment(paired: false))
}
