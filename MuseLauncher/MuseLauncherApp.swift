import SwiftUI

@main
struct MuseLauncherApp: App {
    @StateObject private var accountStore = AccountStore()
    @StateObject private var settings = AppSettings()

    var body: some Scene {
        WindowGroup {
            ContentView(accountStore: accountStore, settings: settings)
                .preferredColorScheme(settings.colorScheme)
        }
    }
}
