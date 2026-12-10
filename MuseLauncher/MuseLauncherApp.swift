import SwiftUI
import UserNotifications

@main
struct MuseLauncherApp: App {
    @StateObject private var accountStore: AccountStore
    @StateObject private var settings: AppSettings
    @StateObject private var webViewPool: WebViewPool
    @StateObject private var quotaStore: QuotaStore
    @StateObject private var taskNotificationCenter: TaskNotificationCenter
    @StateObject private var taskBoard = TaskBoardStore()

    init() {
        let store = AccountStore()
        let prefs = AppSettings()
        let pool = WebViewPool()
        let quotas = QuotaStore(accountStore: store, webViewPool: pool)
        let center = TaskNotificationCenter(settings: prefs, accountStore: store)
        let board = TaskBoardStore()
        _accountStore = StateObject(wrappedValue: store)
        _settings = StateObject(wrappedValue: prefs)
        _webViewPool = StateObject(wrappedValue: pool)
        _quotaStore = StateObject(wrappedValue: quotas)
        _taskNotificationCenter = StateObject(wrappedValue: center)
        _taskBoard = StateObject(wrappedValue: board)

        // Notification tap opens the tapped account; foreground banners
        // are enabled in the center's willPresent (iOS suppresses them
        // by default, and our notifications are foreground-only).
        UNUserNotificationCenter.current().delegate = center
        // Task-probe events from any pooled web view go to the center.
        pool.onTaskEvent = { accountID, event in
            Task { @MainActor in
                await center.handleTaskEvent(accountID: accountID, event: event)
                board.apply(accountID: accountID, event: event)
            }
        }

        // 保证 Documents 目录存在：「文件」App 里 Muse Launcher 文件夹
        // 只在 Documents 目录真实存在后才会出现，光有 UIFileSharingEnabled
        // 还不够——之前没下载过文件时目录可能还没建出来，文件夹就看不到。
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    var body: some Scene {
        WindowGroup {
            ContentView(
                accountStore: accountStore,
                settings: settings,
                webViewPool: webViewPool,
                quotaStore: quotaStore,
                taskNotificationCenter: taskNotificationCenter
            )
            .environmentObject(taskBoard)
            // Theme is applied to the window in AppSettings.applyAppearance()
            // (see the bug note there). didSet does not fire during init, so
            // apply the persisted theme once the window is up.
            .onAppear { settings.applyAppearance() }
        }
    }
}
