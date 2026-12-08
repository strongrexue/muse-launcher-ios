import SwiftUI

/// Left drawer, opened by swiping right from the left edge.
/// iOS Liquid Glass style: frosted material, large rounded right corners,
/// segmented Accounts/Tasks control — not a copy of Android's blue pill
/// tabs and three-icons-per-row layout.
/// One row = avatar + name + login dot / tags + chevron. Tap to switch,
/// swipe left to delete, chevron / long-press for config (avatar, name,
/// tags). Back / forward / refresh and the address bar live in the drawer,
/// since the launcher's own top and bottom bars are gone.
struct AccountDrawerView: View {
    @ObservedObject var accountStore: AccountStore
    @ObservedObject var settings: AppSettings
    let currentAccountID: UUID
    let onSelect: (Account) -> Void
    let onRequestDelete: (Account) -> Void
    let onConfigure: (Account) -> Void
    let onAddAccount: () -> Void
    let onShowGlobalSettings: () -> Void
    let onGoBack: () -> Void
    let onGoForward: () -> Void
    let onRefresh: () -> Void
    let canGoBack: Bool
    let canGoForward: Bool
    let onSubmitAddress: (String) -> Void
    let onClose: () -> Void

    @State private var tab: DrawerTab = .accounts
    @State private var searchText = ""
    @State private var addressText = ""

    enum DrawerTab { case accounts, tasks }

    private var currentAccount: Account? {
        accountStore.accounts.first { $0.id == currentAccountID }
    }

    private var filteredAccounts: [Account] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return accountStore.accounts }
        return accountStore.accounts.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.tags.contains { $0.localizedCaseInsensitiveContains(q) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header: current account, theme toggle, close.
            HStack(spacing: 12) {
                if let account = currentAccount {
                    AvatarView(account: account, size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.name)
                            .font(.title3)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                        Text("\(accountStore.accounts.count) 个账号 · 相互隔离")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button {
                    settings.theme = settings.theme == .dark ? .light : .dark
                } label: {
                    Image(systemName: settings.theme == .dark ? "sun.max.fill" : "moon.fill")
                }
                .modifier(GlassButtonCompat())
                .frame(width: 40, height: 40)
                Button(action: onClose) {
                    Image(systemName: "chevron.left")
                }
                .modifier(GlassButtonCompat())
                .frame(width: 40, height: 40)
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)

            Picker("抽屉", selection: $tab) {
                Text("账号").tag(DrawerTab.accounts)
                Text("任务").tag(DrawerTab.tasks)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, 12)

            // Navigation + address, inside the drawer.
            HStack(spacing: 8) {
                Button(action: onGoBack) {
                    Image(systemName: "chevron.left")
                }
                .modifier(GlassButtonCompat())
                .disabled(!canGoBack)
                Button(action: onGoForward) {
                    Image(systemName: "chevron.right")
                }
                .modifier(GlassButtonCompat())
                .disabled(!canGoForward)
                TextField("搜索或输入网址", text: $addressText)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .keyboardType(.URL)
                    .onSubmit {
                        onSubmitAddress(addressText)
                        addressText = ""
                    }
                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                }
                .modifier(GlassButtonCompat())
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            if tab == .accounts {
                accountsList
            } else {
                tasksList
            }

            // Bottom: add account, global settings / task board.
            VStack(spacing: 8) {
                Button(action: onAddAccount) {
                    Label("添加 Muse 账号", systemImage: "plus.circle")
                        .frame(maxWidth: .infinity)
                }
                .modifier(GlassButtonCompat())
                .frame(height: 44)
                HStack {
                    Button(action: onShowGlobalSettings) {
                        Label("全局设置", systemImage: "gearshape")
                    }
                    .modifier(GlassButtonCompat())
                    Spacer()
                    Button { tab = .tasks } label: {
                        Text("任务板")
                            .fontWeight(.semibold)
                    }
                    .modifier(GlassButtonCompat())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 320)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .onAppear { accountStore.refreshAllLoginStatus() }
    }

    @ViewBuilder
    private var accountsList: some View {
        List {
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索名称或标签", text: $searchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
            }
            ForEach(filteredAccounts) { account in
                let loggedIn = accountStore.loginStatus[account.id] ?? false
                HStack(spacing: 12) {
                    AvatarView(account: account, size: 48)
                    Button { onSelect(account) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(account.name)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(loggedIn ? Color.green : Color.gray)
                                    .frame(width: 7, height: 7)
                                Text(loggedIn ? "已登录" : "未登录")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                ForEach(account.tags, id: \.self) { tag in
                                    Text(tag)
                                        .font(.caption)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(.secondary.opacity(0.15), in: Capsule())
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Button { onConfigure(account) } label: {
                        Image(systemName: "chevron.right")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .listRowBackground(
                    account.id == currentAccountID
                        ? Color.accentColor.opacity(0.12)
                        : Color.clear
                )
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) { onRequestDelete(account) } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
            .onDelete { indexSet in
                if let first = indexSet.first {
                    onRequestDelete(filteredAccounts[first])
                }
            }
            .onMove { source, destination in
                accountStore.moveAccount(from: source, to: destination)
            }
        }
        .listStyle(.plain)
    }

    @ViewBuilder
    private var tasksList: some View {
        List {
            if settings.taskPanelEnabled {
                Section("跨账号简报（前台版）") {
                    ForEach(accountStore.accounts) { account in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(account.name).font(.headline)
                            Text(account.lastURL ?? "还没有打开过页面")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                Text("iOS 上只在前台轮询，后台账号不更新；任务完成提示音同理。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Section {
                    Text("主任务面板未开启。")
                    Button("去全局设置开启") { onShowGlobalSettings() }
                } footer: {
                    Text("实时汇总各账号进行中 / 待审核 / 已完成对话，点击卡片直达并移除。")
                }
            }
        }
        .listStyle(.plain)
    }
}
