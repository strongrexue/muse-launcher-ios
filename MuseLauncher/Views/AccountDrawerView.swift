import SwiftUI

/// Left drawer, opened by swiping right from the left edge.
/// iOS Liquid Glass style: frosted material, large rounded right corners,
/// segmented Accounts/Tasks control — not a copy of Android's blue pill
/// tabs and three-icons-per-row layout.
/// Adaptive width: 72% of the screen, clamped to 260-320pt. 78% was
/// still too wide on iPhone 12 (304pt). iPhone 12 -> ~281pt,
/// Pro Max (430pt) -> ~310pt, iPad -> 320pt.
/// No back/forward/refresh/address row: every page is
/// fixed to muse.ai, Android has no such row either. No separate Task Board
/// button at the bottom: it duplicated the Tasks tab.
/// One row = avatar + name + login dot / tags + chevron. Tap to switch,
/// swipe left to delete, chevron / long-press for config (avatar, name,
/// tags, proxy).
struct AccountDrawerView: View {
    @ObservedObject var accountStore: AccountStore
    @ObservedObject var settings: AppSettings
    let currentAccountID: UUID
    let onSelect: (Account) -> Void
    let onRequestDelete: (Account) -> Void
    let onConfigure: (Account) -> Void
    let onAddAccount: () -> Void
    let onShowGlobalSettings: () -> Void
    let onClose: () -> Void

    @State private var tab: DrawerTab = .accounts
    @State private var searchText = ""

    enum DrawerTab { case accounts, tasks }

    /// Adaptive drawer width, see the header comment.
    static var drawerWidth: CGFloat {
        let screenWidth = UIScreen.main.bounds.width
        return min(max(screenWidth * 0.72, 260), 320)
    }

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
                    AvatarView(account: account, size: 52)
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

            if tab == .accounts {
                // Search sits ABOVE the List, on the glass background, not
                // as a List row: a List row paints a white system
                // background behind the field, which is why the search
                // area looked like a white block in the screenshot.
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索名称或标签", text: $searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.top, 12)
                accountsList
            } else {
                tasksList
            }

            // Bottom: add account, global settings only.
            VStack(spacing: 8) {
                Button(action: onAddAccount) {
                    Label("添加 Muse 账号", systemImage: "plus.circle")
                        .frame(maxWidth: .infinity)
                }
                .modifier(GlassButtonCompat())
                .frame(height: 44)
                Button(action: onShowGlobalSettings) {
                    Label("全局设置", systemImage: "gearshape")
                        .frame(maxWidth: .infinity)
                }
                .modifier(GlassButtonCompat())
                .frame(height: 44)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: AccountDrawerView.drawerWidth)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .onAppear { accountStore.refreshAllLoginStatus() }
    }

    @ViewBuilder
    private var accountsList: some View {
        List {
            ForEach(filteredAccounts) { account in
                let loggedIn = accountStore.loginStatus[account.id] ?? false
                // Whole row switches, chevron still opens config: the row
                // itself is an onTapGesture, the chevron is a real Button.
                // A child Button wins over a parent tap gesture, so tapping
                // the chevron only opens config, tapping anywhere else
                // (avatar, name, tags, blank space) switches accounts.
                HStack(spacing: 12) {
                    AvatarView(account: account, size: 48)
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
                    Spacer()
                    Button { onConfigure(account) } label: {
                        Image(systemName: "chevron.right")
                            .foregroundStyle(.secondary)
                            .padding(8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .contentShape(Rectangle())
                .onTapGesture { onSelect(account) }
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
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder
    private var tasksList: some View {
        // Every row needs an explicit clear background: List rows paint
        // their own white system background by default, which is why the
        // Tasks tab looked like a white block on the glass drawer even
        // though .scrollContentBackground(.hidden) was set. Same fix the
        // search field got: rows must be transparent, glass shows through.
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
                        .listRowBackground(Color.clear)
                    }
                }
                Text("iOS 上只在前台轮询，后台账号不更新；任务完成提示音同理。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    Text("主任务面板未开启。")
                        .listRowBackground(Color.clear)
                    Button("去全局设置开启") { onShowGlobalSettings() }
                        .listRowBackground(Color.clear)
                } footer: {
                    Text("实时汇总各账号进行中 / 待审核 / 已完成对话，点击卡片直达并移除。")
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.clear)
    }
}
