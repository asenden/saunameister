import SwiftUI

@main
struct SaunaApp: App {
    var body: some Scene {
        WindowGroup {
            TabView {
                Tab("Sauna", systemImage: "flame") { Text("Sauna") }
                Tab("Verlauf", systemImage: "clock.arrow.circlepath") { Text("Verlauf") }
                Tab("Programme", systemImage: "list.bullet") { Text("Programme") }
                Tab("Mehr", systemImage: "ellipsis") { Text("Mehr") }
            }
            .tabViewStyle(.sidebarAdaptable)
        }
    }
}
