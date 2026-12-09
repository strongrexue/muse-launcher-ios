import SwiftUI

/// Global settings, Liquid Glass on iOS 26+ (glass buttons / glass cards
/// via the system styles), standard style below that.
/// Mirrors Android v1.5.19-pmo1 where iOS can honestly do it; the iOS-only
/// limits are written in the UI instead of a switch that does nothing.
struct GlobalSettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var taskNotificationCenter: TaskNotificationCenter
    @Environment(\.dismiss) private var dismiss
    @State private var proxyCheckResult: String?
    @State private var proxyChecking = false
    @State private var testNotificationResult: String?
    @State private var testNotificationSending = false

    var body: some View {
        List {
            Section("外观主题") {
                Picker("外观主题", selection: $settings.theme) {
                    ForEach(AppTheme.allCases, id: \.self) { theme in
                        Text(theme.label).tag(theme)
                    }
                }
                .pickerStyle(.segmented)
                .glassListRow()
                Text("当前：\(settings.theme.label)（实时同步网页）")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .glassListRow()
            }

            Section("界面语言") {
                Picker("界面语言", selection: $settings.language) {
                    ForEach(AppLanguage.allCases, id: \.self) { lang in
                        Text(lang.label).tag(lang)
                    }
                }
                .pickerStyle(.segmented)
                .glassListRow()
            }

            Section("自动审批助手") {
                Text("自动点 muse.ai 网页「始终允许 / 允许 / 审核」弹窗（拒绝族与历史记录永不点击）。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .glassListRow()
                Picker("自动审批", selection: $settings.autoApproveLevel) {
                    Text("L0 · 关闭（默认）").tag(0)
                    Text("L1 · 仅当前页").tag(1)
                    Text("L2 · 多账号同步").tag(2)
                }
                .pickerStyle(.inline)
                .glassListRow()
                Label("L2 是前台多账号：其他账号的页面还活着，一起自动点。退后台就都停了。", systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .glassListRow()
                Label("L3 全后台保活在 iOS 上做不了：退后台 5-30 秒系统就挂起进程。", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .glassListRow()
            }

            Section("主任务面板（跨账号简报）") {
                Toggle("开启主任务面板", isOn: $settings.taskPanelEnabled)
                    .glassListRow()
                Text("实时汇总各账号进行中 / 待审核 / 已完成对话，点击卡片直达并移除。iOS 上只在前台轮询，后台账号不更新。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .glassListRow()
            }

            Section("任务完成提示音") {
                Toggle("任务完成时响铃", isOn: $settings.taskCompleteSoundEnabled)
                    .glassListRow()
                Text("任一账号回复完成时响铃。iOS 后台账号完成时不保证能响。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .glassListRow()
            }

            Section("系统通知") {
                Toggle("系统通知", isOn: $settings.systemNotificationsEnabled)
                    .glassListRow()
                Text("账号任务需要审核或完成时发一条系统通知，点通知可直接切到该账号。只在 App 处于前台时有效：iOS 退后台 5-30 秒就挂起进程，收不到。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .glassListRow()
                Button(testNotificationSending ? "发送中…" : "发送测试通知") {
                    testNotificationSending = true
                    testNotificationResult = nil
                    Task {
                        testNotificationResult = await taskNotificationCenter.sendTestNotification()
                        testNotificationSending = false
                    }
                }
                .disabled(testNotificationSending || !settings.systemNotificationsEnabled)
                .modifier(GlassButtonCompat())
                .glassListRow()
                if let testNotificationResult {
                    Text(testNotificationResult)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .glassListRow()
                }
            }

            Section("全局代理检测") {
                Text("检测当前网络的出口 IP / 国家（不走任何账号代理）。每账号的代理在账号设置里单独检测。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .glassListRow()
                Button(proxyChecking ? "检测中…" : "开始检测") {
                    proxyChecking = true
                    proxyCheckResult = nil
                    Task {
                        do {
                            let (data, _) = try await URLSession.shared.data(from: URL(string: "https://ipinfo.io/json")!)
                            struct Info: Decodable { var ip: String; var country: String?; var city: String? }
                            let info = try JSONDecoder().decode(Info.self, from: data)
                            proxyCheckResult = "出口 IP：\(info.ip) · \(info.country ?? "") \(info.city ?? "")"
                        } catch {
                            proxyCheckResult = "检测失败：\(error.localizedDescription)"
                        }
                        proxyChecking = false
                    }
                }
                .disabled(proxyChecking)
                .modifier(GlassButtonCompat())
                .glassListRow()
                if let proxyCheckResult {
                    Text(proxyCheckResult).font(.footnote)
                        .glassListRow()
                }
            }

            Section("下载目录") {
                Label("默认保存到「文件」App 的 Documents 目录。", systemImage: "folder")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .glassListRow()
            }

            Section("版本更新") {
                Label("iOS 自签 IPA 不能在应用内安装新版，这里只检查 GitHub Releases 并给出下载链接。", systemImage: "arrow.down.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .glassListRow()
                Button("检查更新") {}
                    .disabled(true)
                    .modifier(GlassButtonCompat())
                    .glassListRow()
            }

            Section("账号同步（NAS）") {
                Label("下一期：通过 WebDAV 同步账号资料到主 NAS。只同步名字 / 头像 / 标签 / 代理，登录态换设备要重新登录。", systemImage: "externaldrive")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .glassListRow()
            }
        }
        .glassList()
        .navigationTitle("全局设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") { dismiss() }
                    .modifier(GlassButtonCompat())
            }
        }
    }
}
