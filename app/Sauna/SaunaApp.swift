import SwiftUI

@main
struct SaunaApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var environment: AppEnvironment = {
        #if DEBUG
        // Layout checks in the simulator without pairing: launch with -demo-off or -demo-heating.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-demo-off") { return PreviewData.environment(paired: true, scenario: .off) }
        if arguments.contains("-demo-heating") { return PreviewData.environment(paired: true) }
        if arguments.contains("-demo-offline") { return PreviewData.environment(paired: true, scenario: .offline) }
        if arguments.contains("-demo-cabin-check") { return PreviewData.environment(paired: true, scenario: .cabinCheck) }
        if UserDefaults.standard.integer(forKey: "demo-session") > 0 {
            let environment = PreviewData.environment(paired: true, scenario: .off)
            environment.selectedTab = .history
            return environment
        }
        #endif
        return AppEnvironment.live()
    }()

    var body: some Scene {
        WindowGroup {
            RootView(environment: environment)
                .onChange(of: environment.session.map { ObjectIdentifier($0) }) {
                    appDelegate.pairingChanged()
                }
        }
    }
}
