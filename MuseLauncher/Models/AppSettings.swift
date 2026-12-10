import Foundation
import SwiftUI
import UIKit

/// Global settings. Mirrors the Android v1.5.19-pmo1 global settings page
/// where iOS can honestly do it; iOS-only limits are noted in the UI, not
/// hidden behind a switch that does nothing.
///
/// - Theme / language / download folder: native, works.
/// - Auto-approve: L0 off, L1 current page, L2 all accounts while the
///   app is in the foreground (hidden pooled web views are still alive,
///   so their approve buttons can be clicked too). L3 full background
///   keep-alive cannot work on iOS: the system suspends the app 5-30s
///   after it goes to the background, so it is not offered.
/// - Main task panel / task-complete sound: foreground only, same reason.
/// - Version update: iOS sideloaded IPAs cannot self-install, so this only
///   checks GitHub Releases and shows the download link.
enum AppTheme: String, Codable, CaseIterable {
    case system, light, dark
    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "日间"
        case .dark: return "夜间"
        }
    }
}

enum AppLanguage: String, Codable, CaseIterable {
    case system, zh, en
    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .zh: return "简体中文"
        case .en: return "English"
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    @Published var theme: AppTheme {
        didSet {
            save()
            applyAppearance()
        }
    }
    @Published var language: AppLanguage {
        didSet { save() }
    }
    /// 0 = off, 1 = current page only, 2 = all accounts (foreground).
    /// 3 (background keep-alive) is not offered on iOS.
    @Published var autoApproveLevel: Int {
        didSet { save() }
    }
    @Published var taskPanelEnabled: Bool {
        didSet { save() }
    }
    @Published var taskCompleteSoundEnabled: Bool {
        didSet { save() }
    }
    /// Native system notifications for task approval / completion. Default
    /// on. Foreground-only: iOS suspends the app 5-30s after it goes to
    /// the background, so no background monitoring is possible.
    @Published var systemNotificationsEnabled: Bool {
        didSet { save() }
    }
    /// Whether the iOS notification permission has been requested already
    /// (asked once, not on every launch).
    @Published var notificationPermissionRequested: Bool {
        didSet { save() }
    }

    private let defaults: UserDefaults
    private let prefix = "MuseLauncher.settings.v1."

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        theme = AppTheme(rawValue: defaults.string(forKey: prefix + "theme") ?? "") ?? .system
        language = AppLanguage(rawValue: defaults.string(forKey: prefix + "language") ?? "") ?? .system
        autoApproveLevel = defaults.object(forKey: prefix + "autoApprove") as? Int ?? 0
        taskPanelEnabled = defaults.object(forKey: prefix + "taskPanel") as? Bool ?? false
        taskCompleteSoundEnabled = defaults.object(forKey: prefix + "taskSound") as? Bool ?? false
        systemNotificationsEnabled = defaults.object(forKey: prefix + "systemNotifications") as? Bool ?? true
        notificationPermissionRequested = defaults.object(forKey: prefix + "notificationPermissionRequested") as? Bool ?? false
    }

    private func save() {
        defaults.set(theme.rawValue, forKey: prefix + "theme")
        defaults.set(language.rawValue, forKey: prefix + "language")
        defaults.set(autoApproveLevel, forKey: prefix + "autoApprove")
        defaults.set(taskPanelEnabled, forKey: prefix + "taskPanel")
        defaults.set(taskCompleteSoundEnabled, forKey: prefix + "taskSound")
        defaults.set(systemNotificationsEnabled, forKey: prefix + "systemNotifications")
        defaults.set(notificationPermissionRequested, forKey: prefix + "notificationPermissionRequested")
    }

    /// Apply the theme to every window directly. SwiftUI's `.preferredColorScheme`
    /// has a long-standing bug: switching it from a concrete value (.light/.dark)
    /// back to nil (.system) does not refresh the interface — the app stays on
    /// the old scheme until relaunch. Setting `overrideUserInterfaceStyle` on
    /// the window avoids that entirely: `.unspecified` hands control back to
    /// the system and follows its day/night changes live, while sheets and
    /// hosted web views inherit the window's style.
    func applyAppearance() {
        let style: UIUserInterfaceStyle
        switch theme {
        case .system: style = .unspecified
        case .light: style = .light
        case .dark: style = .dark
        }
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}
