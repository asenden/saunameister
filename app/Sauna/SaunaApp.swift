import SwiftUI

@main
struct SaunaApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var environment = AppEnvironment.live()

    var body: some Scene {
        WindowGroup {
            RootView(environment: environment)
                .onChange(of: environment.session.map { ObjectIdentifier($0) }) {
                    appDelegate.pairingChanged()
                }
        }
    }
}
