import SwiftUI

@main
struct MuseLauncherApp: App {
    @StateObject private var accountStore = AccountStore()

    var body: some Scene {
        WindowGroup {
            ContentView(accountStore: accountStore)
        }
    }
}
