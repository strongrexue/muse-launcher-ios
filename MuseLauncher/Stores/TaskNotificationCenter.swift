import AudioToolbox
import Foundation
import UIKit
import UserNotifications

/// Receives task events from the page probes (via WebViewPool.onTaskEvent)
/// and turns them into system notifications and the completion sound.
/// @MainActor: it is driven from the main thread and owns the dedupe
/// state. Also the UNUserNotificationCenter delegate: it shows the banner
/// even while the app is in the foreground (iOS suppresses foreground
/// banners by default — and our notifications are foreground-only, since
/// iOS suspends the app 5-30s after it goes to the background), and
/// switching to the tapped account.
///
/// Port of the Android MainActivity wiring (maybeNotifyTaskCompleted /
/// maybeNotifyPending / maybePlayCompletionSound / flushPendingNotifications
/// / clearPendingNotificationForViewing), with the Android
/// SystemNotificationHelper rules (15s completed dedupe, shouldNotify).
@MainActor
final class TaskNotificationCenter: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    private let settings: AppSettings
    private let accountStore: AccountStore

    /// The account currently on screen, and the URL it is showing. Used
    /// for the shouldNotify "viewing the same context" check.
    private var currentAccountID: UUID?
    private var currentURLString = ""
    /// True while the app is not the active foreground app.
    private var isInBackground = false

    private var lastCompletionNotificationAt: [String: Date] = [:]
    private var lastCompletionSoundAt: [String: Date] = [:]
    private var pendingNotifiedKeys: Set<String> = []
    private var pendingShownAccounts: Set<UUID> = []

    init(settings: AppSettings, accountStore: AccountStore) {
        self.settings = settings
        self.accountStore = accountStore
        super.init()
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.isInBackground = true }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.isInBackground = false }
        }
    }

    // MARK: - Current account

    /// Called when the visible account changes (and when its URL changes,
    /// via updateCurrentURL). Switching to an account clears its pending
    /// notification: the user is looking at it now, and the dedupe resets
    /// so leaving and coming back can remind again.
    func setCurrentAccount(_ id: UUID?, url: String) {
        let changed = currentAccountID != id
        currentAccountID = id
        currentURLString = url
        if let id, changed {
            clearPendingNotificationForViewing(id)
        }
    }

    func updateCurrentURL(_ url: String) {
        currentURLString = url
    }

    // MARK: - Task events

    func handleTaskEvent(accountID: UUID, event: TaskProbe.ParsedTaskEvent) async {
        guard accountStore.accounts.contains(where: { $0.id == accountID }) else { return }
        switch event.type {
        case "completed":
            let notified = await maybeNotifyTaskCompleted(accountID, event)
            if !notified { maybePlayCompletionSound(accountID, event.url) }
            clearPending(for: accountID)
        case "review":
            await maybeNotifyPending(accountID, event)
        default:
            break
        }
    }

    /// Task-completed notification. Returns true when a notification was
    /// actually posted (the caller then skips the completion sound, so the
    /// user is not pinged twice). A same-account same-chat completion
    /// within 15s is deduped and also counts as notified.
    private func maybeNotifyTaskCompleted(_ accountID: UUID, _ event: TaskProbe.ParsedTaskEvent) async -> Bool {
        guard settings.systemNotificationsEnabled else { return false }
        let key = SystemNotificationHelper.completedKey(accountID: accountID, chatURL: event.url)
        let now = Date()
        if let last = lastCompletionNotificationAt[key],
           now.timeIntervalSince(last) < SystemNotificationHelper.completedDedupeInterval {
            return true
        }
        let sameAccount = currentAccountID == accountID
        var viewingSameChat = false
        if sameAccount {
            let eventNorm = TaskProbe.normalizeChatUrl(event.url)
            let currentNorm = TaskProbe.normalizeChatUrl(currentURLString)
            viewingSameChat = !eventNorm.isEmpty && eventNorm == currentNorm
        }
        guard SystemNotificationHelper.shouldNotify(
            inBackground: isInBackground, sameAccount: sameAccount, viewingSameContext: viewingSameChat
        ) else {
            lastCompletionNotificationAt[key] = now
            return false
        }
        let accountName = accountStore.accounts.first { $0.id == accountID }?.name ?? ""
        let posted = await SystemNotificationHelper.notifyCompleted(
            accountID: accountID, accountName: accountName,
            eventTitle: event.title, eventSummary: event.summary, chatURL: event.url
        )
        if posted { lastCompletionNotificationAt[key] = now }
        return posted
    }

    /// Pending-approval notification. The probe reports one review event
    /// per task; the key dedupes re-reports of the same request, and a
    /// notification that is already showing is only re-posted when a new
    /// request appears. A foreground-suppressed request is cleared (not
    /// remembered), so leaving the account or backgrounding the app can
    /// remind again.
    private func maybeNotifyPending(_ accountID: UUID, _ event: TaskProbe.ParsedTaskEvent) async -> Bool {
        guard settings.systemNotificationsEnabled else { return false }
        let question = event.title.isEmpty ? event.summary : event.title
        let key = SystemNotificationHelper.pendingKey(accountID: accountID, requestText: question)
        let sameAccount = currentAccountID == accountID
        var viewingSameContext = false
        if sameAccount {
            let eventNorm = TaskProbe.normalizeChatUrl(event.url)
            let currentNorm = TaskProbe.normalizeChatUrl(currentURLString)
            viewingSameContext = !eventNorm.isEmpty && eventNorm == currentNorm
        }
        guard SystemNotificationHelper.shouldNotify(
            inBackground: isInBackground, sameAccount: sameAccount, viewingSameContext: viewingSameContext
        ) else {
            clearPendingNotificationForViewing(accountID)
            return false
        }
        let hasUnnotified = !pendingNotifiedKeys.contains(key)
        if !hasUnnotified && pendingShownAccounts.contains(accountID) { return false }
        let accountName = accountStore.accounts.first { $0.id == accountID }?.name ?? ""
        let posted = await SystemNotificationHelper.notifyPending(
            accountID: accountID, accountName: accountName, count: 1, question: question
        )
        if posted {
            pendingNotifiedKeys.insert(key)
            pendingShownAccounts.insert(accountID)
        }
        return posted && hasUnnotified
    }

    /// Completion sound (the existing taskCompleteSoundEnabled switch).
    /// Only when no notification was posted for this completion, and at
    /// most once per account + chat per 15s.
    private func maybePlayCompletionSound(_ accountID: UUID, _ chatURL: String) {
        guard settings.taskCompleteSoundEnabled else { return }
        let key = "\(accountID.uuidString)|\(chatURL)"
        let now = Date()
        if let last = lastCompletionSoundAt[key], now.timeIntervalSince(last) < 15 { return }
        lastCompletionSoundAt[key] = now
        // Android plays the default notification ringtone; iOS has no
        // direct in-app equivalent, so play a short system chime.
        AudioServicesPlaySystemSound(1005)
    }

    // MARK: - Clearing

    /// The pending request went away (task completed, prompt dismissed):
    /// cancel the notification and drop the dedupe state for the account.
    func clearPending(for accountID: UUID) {
        SystemNotificationHelper.cancelPending(accountID: accountID)
        pendingShownAccounts.remove(accountID)
        // Set/Dictionary have no removeAll(where:); filter-reassign instead.
        pendingNotifiedKeys = Set(pendingNotifiedKeys.filter { !$0.hasPrefix(accountID.uuidString + "|") })
    }

    /// The user is looking at the account now: cancel its pending
    /// notification and reset the dedupe, so a later departure can remind
    /// again. (Android clearPendingNotificationForViewing.)
    private func clearPendingNotificationForViewing(_ accountID: UUID) {
        if pendingShownAccounts.remove(accountID) != nil {
            SystemNotificationHelper.cancelPending(accountID: accountID)
        }
        pendingNotifiedKeys = Set(pendingNotifiedKeys.filter { !$0.hasPrefix(accountID.uuidString + "|") })
    }

    /// Cancel every notification this feature can have posted (used when
    /// the master switch is turned off).
    func cancelAll() {
        SystemNotificationHelper.cancelAll(accountIDs: accountStore.accounts.map { $0.id })
        pendingShownAccounts.removeAll()
        pendingNotifiedKeys.removeAll()
    }

    /// Cancel an account's notifications (account deleted).
    func cancelForAccount(_ accountID: UUID) {
        SystemNotificationHelper.cancelForAccount(accountID: accountID)
        pendingShownAccounts.remove(accountID)
        pendingNotifiedKeys = Set(pendingNotifiedKeys.filter { !$0.hasPrefix(accountID.uuidString + "|") })
        lastCompletionNotificationAt = lastCompletionNotificationAt.filter { !$0.key.hasPrefix(accountID.uuidString + "|") }
        lastCompletionSoundAt = lastCompletionSoundAt.filter { !$0.key.hasPrefix(accountID.uuidString + "|") }
    }

    // MARK: - Test notification

    /// Send a test notification and report the outcome as a plain string
    /// for the settings UI. The master switch being off does not turn
    /// itself on; the user is told to enable it first. An undetermined
    /// permission is requested once (and remembered), a denied permission
    /// is reported instead of failing silently.
    func sendTestNotification() async -> String {
        guard settings.systemNotificationsEnabled else {
            return "请先开启系统通知"
        }
        let status = await SystemNotificationHelper.authorizationStatus()
        if status == .notDetermined {
            settings.notificationPermissionRequested = true
            let granted = await SystemNotificationHelper.requestAuthorization()
            if !granted {
                return "通知权限未授予，请在系统设置中允许通知后重试"
            }
        } else if status != .authorized && status != .provisional && status != .ephemeral {
            return "通知权限未授予，请在系统设置中允许通知后重试"
        }
        let posted = await SystemNotificationHelper.notifyTest()
        return posted ? "测试通知已发送" : "发送失败：请检查通知权限与系统设置"
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// Show the banner (and sound) even while the app is in the foreground.
    /// iOS suppresses foreground banners by default, and our notifications
    /// are foreground-only, so without this the user would never see them.
    /// nonisolated: the delegate is called from a nonisolated context and
    /// the parameter types are non-Sendable; this body touches no state.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .badge]
    }

    /// Tapping a notification opens the app on that account. A test
    /// notification (no account) just opens the app.
    /// nonisolated for the same reason as willPresent: only Sendable
    /// values (the account id string) are extracted here, then the
    /// account-store work hops to the MainActor.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard let idString = response.notification.request.content.userInfo["accountID"] as? String,
              let id = UUID(uuidString: idString) else { return }
        await MainActor.run {
            guard accountStore.accounts.contains(where: { $0.id == id }) else { return }
            accountStore.lastOpenedAccountID = id
        }
    }
}
