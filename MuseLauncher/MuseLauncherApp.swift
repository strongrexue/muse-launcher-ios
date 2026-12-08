import SwiftUI

@main
struct MuseLauncherApp: App {
    @StateObject private var accountStore = AccountStore()
    @StateObject private var settings = AppSettings()
    @StateObject private var webViewPool = WebViewPool()

    init() {
        // 保证 Documents 目录存在：「文件」App 里 Muse Launcher 文件夹
        // 只在 Documents 目录真实存在后才会出现，光有 UIFileSharingEnabled
        // 还不够——之前没下载过文件时目录可能还没建出来，文件夹就看不到。
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    var body: some Scene {
        WindowGroup {
            ContentView(accountStore: accountStore, settings: settings, webViewPool: webViewPool)
                .preferredColorScheme(settings.colorScheme)
        }
    }
}
