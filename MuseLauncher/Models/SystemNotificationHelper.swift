import Foundation
import UserNotifications

/// iOS native system notifications (UNUserNotificationCenter local
/// notifications; no remote-push entitlement is needed). Port of the
/// friend's Android SystemNotificationHelper, same design rules:
///
/// - Pending (waiting approval) and completed (task finished) are separate
///   types. One stable identifier per account + type, so re-posting updates
///   the same notification instead of stacking a new one.
/// - The notification carries only accountID / type / URL in userInfo — no
///   cookies, tokens or other credentials. There are no approve/reply
///   actions on the notification: confirming still has to happen inside
///   the app, by the user tapping through.
/// - Pure logic (stable IDs, dedupe keys, text sanitising, the
///   foreground-suppression rule) does not depend on UIKit.
///
/// Foreground note: iOS suspends the app 5-30s after it goes to the
/// background, so task detection only runs while the app is in the
/// foreground. The notification still matters there: it tells the user
/// about another account's task while they are looking at a different
/// account's page.
enum SystemNotificationHelper {
    enum NotificationType: String {
        case pending, completed, test
    }

    static let maxTitleChars = 64
    static let maxBodyChars = 180
    /// Same-account same-chat completion dedupe window (Android: 15s).
    static let completedDedupeInterval: TimeInterval = 15

    // MARK: - Pure logic

    /// Stable notification identifier per account + type. Re-posting with
    /// the same identifier replaces the delivered notification.
    static func notificationIdentifier(accountID: UUID?, type: NotificationType) -> String {
        switch type {
        case .test:
            return "muse.notification.test"
        case .pending, .completed:
            return "muse.notification.\(type.rawValue).\(accountID?.uuidString ?? "unknown")"
        }
    }

    static func pendingKey(accountID: UUID, requestText: String) -> String {
        "\(accountID.uuidString)|pending|\(sanitize(requestText, maxChars: 512))"
    }

    static func completedKey(accountID: UUID, chatURL: String) -> String {
        "\(accountID.uuidString)|completed|\(TaskProbe.normalizeChatUrl(chatURL))"
    }

    /// Collapse whitespace and truncate; a truncated text ends with an
    /// ellipsis. Swift's prefix(_:) is grapheme-cluster safe, so an emoji
    /// is never cut in half.
    static func sanitize(_ raw: String?, maxChars: Int) -> String {
        guard let raw else { return "" }
        let cleaned = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let limit = max(1, maxChars)
        guard cleaned.count > limit else { return cleaned }
        let head = String(cleaned.prefix(max(0, limit - 1))).trimmingCharacters(in: .whitespaces)
        return head + "…"
    }

    /// Foreground-suppression rule (Android shouldNotify):
    /// - App in the background / locked: notify.
    /// - App in the foreground but the event belongs to another account: notify.
    /// - App in the foreground and the user is looking at the same account's
    ///   matching context (the approval prompt / the same chat): do not
    ///   disturb them with a duplicate.
    /// - Same account but a different context: notify.
    static func shouldNotify(inBackground: Bool, sameAccount: Bool, viewingSameContext: Bool) -> Bool {
        if inBackground { return true }
        if !sameAccount { return true }
        return !viewingSameContext
    }

    // MARK: - Authorization

    static func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// Ask the system for alert + sound + badge permission. Returns whether
    /// it was granted.
    static func requestAuthorization() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            return false
        }
    }

    /// Whether a notification can actually be posted right now (app switch
    /// on + system permission granted). The caller passes the app switch.
    static func canPost(appSwitchOn: Bool) async -> Bool {
        guard appSwitchOn else { return false }
        switch await authorizationStatus() {
        case .authorized, .provisional, .ephemeral:
            return true
        default:
            return false
        }
    }

    // MARK: - Posting

    /// Send or update one account's pending-approval summary notification.
    /// `alert` only matters for the caller's dedupe bookkeeping; iOS
    /// replaces the notification with the same identifier either way.
    static func notifyPending(accountID: UUID, accountName: String, count: Int, question: String) async -> Bool {
        let name = sanitize(accountName, maxChars: 32)
        let displayName = name.isEmpty ? "账号" : name
        let title = sanitize("「\(displayName)」有 \(max(1, count)) 个待确认请求", maxChars: maxTitleChars)
        var body = sanitize(question, maxChars: maxBodyChars)
        if body.isEmpty { body = "等待审核确认" }
        return await post(
            accountID: accountID,
            type: .pending,
            title: title,
            body: body,
            url: "",
            sound: .default
        )
    }

    /// Send or update one account's task-completed notification. The body
    /// prefers the summary, then the title.
    static func notifyCompleted(accountID: UUID, accountName: String, eventTitle: String, eventSummary: String, chatURL: String) async -> Bool {
        let name = sanitize(accountName, maxChars: 32)
        let displayName = name.isEmpty ? "账号" : name
        let title = sanitize("「\(displayName)」任务完成", maxChars: maxTitleChars)
        var body = sanitize(eventSummary, maxChars: maxBodyChars)
        if body.isEmpty { body = sanitize(eventTitle, maxChars: maxBodyChars) }
        if body.isEmpty { body = "回复已完成" }
        let safeURL = chatURL.contains("muse.ai") ? TaskProbe.normalizeChatUrl(chatURL) : ""
        return await post(
            accountID: accountID,
            type: .completed,
            title: title,
            body: body,
            url: safeURL,
            sound: .default
        )
    }

    /// Send a clearly labelled test notification. Not bound to an account;
    /// tapping it just opens the app.
    static func notifyTest() async -> Bool {
        await post(
            accountID: nil,
            type: .test,
            title: "测试通知",
            body: "系统通知已开启，任务完成与待确认时会收到提醒。",
            url: "",
            sound: .default
        )
    }

    private static func post(accountID: UUID?, type: NotificationType, title: String, body: String, url: String, sound: UNNotificationSound?) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let sound { content.sound = sound }
        var userInfo: [String: Any] = ["type": type.rawValue]
        if let accountID { userInfo["accountID"] = accountID.uuidString }
        if !url.isEmpty { userInfo["url"] = url }
        content.userInfo = userInfo
        // Same-account notifications group into one thread in Notification
        // Center; the test notification gets its own thread.
        content.threadIdentifier = accountID.map { "muse.\($0.uuidString)" } ?? "muse.test"
        let request = UNNotificationRequest(
            identifier: notificationIdentifier(accountID: accountID, type: type),
            content: content,
            trigger: nil
        )
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Cancelling

    static func cancelPending(accountID: UUID) {
        cancel(identifier: notificationIdentifier(accountID: accountID, type: .pending))
    }

    static func cancelCompleted(accountID: UUID) {
        cancel(identifier: notificationIdentifier(accountID: accountID, type: .completed))
    }

    static func cancelForAccount(accountID: UUID) {
        cancelPending(accountID: accountID)
        cancelCompleted(accountID: accountID)
    }

    /// Cancel every notification this feature can have posted, for the
    /// given accounts (covers ones still sitting in Notification Center
    /// after a restart, since the identifiers are stable).
    static func cancelAll(accountIDs: [UUID]) {
        var identifiers: [String] = [notificationIdentifier(accountID: nil, type: .test)]
        for id in accountIDs {
            identifiers.append(notificationIdentifier(accountID: id, type: .pending))
            identifiers.append(notificationIdentifier(accountID: id, type: .completed))
        }
        cancel(identifiers: identifiers)
    }

    private static func cancel(identifier: String) {
        cancel(identifiers: [identifier])
    }

    private static func cancel(identifiers: [String]) {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }
}
