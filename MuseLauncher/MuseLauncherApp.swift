import SwiftUI

@main
struct MuseLauncherApp: App {
    @StateObject private var accountStore = AccountStore()
    @StateObject private var settings = AppSettings()
    @StateObject private var webViewPool = WebViewPool()

    var body: some Scene {
        WindowGroup {
            ContentView(accountStore: accountStore, settings: settings, webViewPool: webViewPool)
                .preferredColorScheme(settings.colorScheme)
        }
    }
}
