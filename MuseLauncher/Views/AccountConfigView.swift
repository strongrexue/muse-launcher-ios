import SwiftUI
import PhotosUI

/// Per-account config, opened from the account sheet's chevron / long-press.
/// Liquid Glass on iOS 26+, standard card style below that.
/// Avatar: 1-2 characters / emoji, or an uploaded square image.
/// Name, tags (comma separated), and per-account proxy: http/https/socks5
/// + credentials, applied for real via WKWebsiteDataStore.proxyConfigurations
/// (iOS 17+). The proxy is only saved after a health check passes:
/// the check fetches ipinfo.io/json through the proxy and shows the exit
/// IP / country, like Android. Password goes to the Keychain, never to
/// UserDefaults.
struct AccountConfigView: View {
    @ObservedObject var accountStore: AccountStore
    let account: Account
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var avatarText: String
    @State private var tagsText: String
    @State private var avatarImageData: Data?
    @State private var photoItem: PhotosPickerItem?
    @State private var proxyEnabled: Bool
    @State private var proxyScheme: ProxyScheme
    @State private var proxyHost: String
    @State private var proxyPort: String
    @State private var proxyUsername: String
    @State private var proxyPassword: String
    @State private var proxyTestResult: String?
    @State private var proxyTestPassed = false
    @State private var proxyTesting = false

    init(accountStore: AccountStore, account: Account) {
        self.accountStore = accountStore
        self.account = account
        _name = State(initialValue: account.name)
        _avatarText = State(initialValue: account.avatarText ?? "")
        _tagsText = State(initialValue: account.tags.joined(separator: "，"))
        _avatarImageData = State(initialValue: account.avatarImageData)
        let proxy = account.proxy ?? ProxyConfig()
        _proxyEnabled = State(initialValue: proxy.enabled)
        _proxyScheme = State(initialValue: proxy.scheme)
        _proxyHost = State(initialValue: proxy.host)
        _proxyPort = State(initialValue: proxy.port == 0 ? "" : String(proxy.port))
        _proxyUsername = State(initialValue: proxy.username ?? "")
        _proxyPassword = State(initialValue: KeychainHelper.getProxyPassword(accountID: account.id) ?? "")
        _proxyTestPassed = State(initialValue: proxy.enabled)
    }

    private var proxyConfig: ProxyConfig {
        ProxyConfig(
            enabled: proxyEnabled,
            scheme: proxyScheme,
            host: proxyHost.trimmingCharacters(in: .whitespacesAndNewlines),
            port: Int(proxyPort) ?? 0,
            username: proxyUsername.isEmpty ? nil : proxyUsername
        )
    }

    private var tags: [String] {
        tagsText.split { $0 == "," || $0 == "，" || $0 == " " }
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private var preview: Account {
        var copy = account
        copy.name = name.isEmpty ? account.name : name
        copy.avatarText = avatarText.isEmpty ? nil : avatarText
        copy.avatarImageData = avatarImageData
        copy.tags = tags
        return copy
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    AvatarView(account: preview, size: 72)
                    VStack(alignment: .leading, spacing: 8) {
                        PhotosPicker(selection: $photoItem, matching: .images) {
                            Label("上传头像图片", systemImage: "photo")
                        }
                        .modifier(GlassButtonCompat())
                        if avatarImageData != nil {
                            Button("恢复文字头像", role: .destructive) {
                                avatarImageData = nil
                            }
                            .font(.footnote)
                        }
                    }
                }
                .padding(.vertical, 4)
                .glassListRow()
                TextField("头像文字：1-2 个字或一个 Emoji", text: $avatarText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .glassListRow()
            } header: {
                Text("头像")
            } footer: {
                Text("不上传图片时，显示这里的文字；留空用名字首字。")
            }

            Section("名称") {
                TextField("账号名称", text: $name)
                    .glassListRow()
            }

            Section("标签") {
                TextField("用逗号分隔，如：工作，主账号", text: $tagsText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .glassListRow()
                if !tags.isEmpty {
                    HStack {
                        ForEach(tags, id: \.self) { tag in
                            Text(tag)
                                .font(.caption)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.secondary.opacity(0.15), in: Capsule())
                        }
                    }
                    .glassListRow()
                }
            }

            Section("代理") {
                Toggle("启用每账号独立代理", isOn: $proxyEnabled)
                    .glassListRow()
                if proxyEnabled {
                    Picker("协议", selection: $proxyScheme) {
                        ForEach(ProxyScheme.allCases, id: \.self) { scheme in
                            Text(scheme.label).tag(scheme)
                        }
                    }
                    .pickerStyle(.segmented)
                    .glassListRow()
                    TextField("代理地址，如 127.0.0.1 或 proxy.example.com", text: $proxyHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .glassListRow()
                    TextField("端口，如 7890", text: $proxyPort)
                        .keyboardType(.numberPad)
                        .glassListRow()
                    TextField("用户名（可选）", text: $proxyUsername)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .glassListRow()
                    SecureField("密码（可选，存钥匙串）", text: $proxyPassword)
                        .glassListRow()
                    Button(proxyTesting ? "检测中…" : "开始检测") {
                        proxyTesting = true
                        proxyTestResult = nil
                        proxyTestPassed = false
                        Task {
                            let result = await WebViewPool.testProxy(proxyConfig, accountID: account.id, password: proxyPassword.isEmpty ? nil : proxyPassword)
                            proxyTesting = false
                            switch result {
                            case .success(let info):
                                proxyTestResult = "检测通过，出口 IP：\(info)"
                                proxyTestPassed = true
                            case .failure(let error):
                                let code = (error as NSError).code
                                proxyTestResult = "检测失败：\(error.localizedDescription) (\(code))"
                                proxyTestPassed = false
                            }
                        }
                    }
                    .disabled(!proxyConfig.isValid || proxyTesting)
                    .modifier(GlassButtonCompat())
                    .glassListRow()
                    if let proxyTestResult {
                        Text(proxyTestResult)
                            .font(.footnote)
                            .foregroundStyle(proxyTestPassed ? .green : .red)
                            .glassListRow()
                    }
                    Text("只有检测通过才保存，代理只对这个账号生效，改代理后该账号的网页会重建一次。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .glassListRow()
                }
            }
        }
        .glassList()
        .navigationTitle("账号设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
                    .modifier(GlassButtonCompat())
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    accountStore.renameAccount(account, to: name)
                    let proxy = proxyEnabled ? proxyConfig : nil
                    accountStore.updateAccount(
                        account,
                        avatarText: avatarText.isEmpty ? nil : avatarText,
                        avatarImageData: avatarImageData,
                        tags: tags,
                        proxy: proxy
                    )
                    if let proxy, proxy.username != nil, !proxyPassword.isEmpty {
                        KeychainHelper.saveProxyPassword(proxyPassword, accountID: account.id)
                    } else if proxy == nil {
                        KeychainHelper.deleteProxyPassword(accountID: account.id)
                    }
                    dismiss()
                }
                .disabled(
                    name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || (proxyEnabled && !proxyTestPassed)
                )
                .modifier(GlassButtonCompat())
            }
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    avatarImageData = data
                }
            }
        }
        .onChange(of: proxyHost) { _, _ in proxyTestPassed = false }
        .onChange(of: proxyPort) { _, _ in proxyTestPassed = false }
        .onChange(of: proxyScheme) { _, _ in proxyTestPassed = false }
    }
}
