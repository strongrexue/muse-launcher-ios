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
    @ObservedObject var quotaStore: QuotaStore
    @EnvironmentObject var taskBoard: TaskBoardStore
    let currentAccountID: UUID
    let onSelect: (Account) -> Void
    let onBestQuota: () -> Void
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

    /// The account Best Quota would switch to, or nil when no
    /// account has quota data yet (the button is then disabled).
    private var bestQuota: Account? {
        quotaStore.bestQuotaAccount()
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
            // Header: the account name owns a full row; the count/theme/
            // close controls sit on the row below so long names are not
            // squeezed by "n accounts · isolated" or the two buttons.
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if let account = currentAccount {
                        AvatarView(account: account, size: 36)
                        Text(account.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    if currentAccount != nil {
                        Text("\(accountStore.accounts.count) 个账号 · 相互隔离")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    Spacer(minLength: 0)
                    Button {
                        settings.theme = settings.theme == .dark ? .light : .dark
                    } label: {
                        Image(systemName: settings.theme == .dark ? "sun.max.fill" : "moon.fill")
                    }
                    .modifier(GlassButtonCompat())
                    .frame(width: 28, height: 28)
                    Button(action: onClose) {
                        Image(systemName: "chevron.left")
                    }
                    .modifier(GlassButtonCompat())
                    .frame(width: 28, height: 28)
                }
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

            // Bottom: icon-only row (best quota / add / settings), matching
            // the compact icon strip the top bar used to have.
            HStack(spacing: 10) {
                Button { onBestQuota() } label: {
                    Image(systemName: "bolt.fill")
                }
                .modifier(GlassButtonCompat())
                .frame(maxWidth: .infinity, minHeight: 44)
                .disabled(bestQuota == nil)
                .accessibilityLabel(bestQuota == nil ? "暂无额度数据（登录后打开抽屉自动同步）" : "切换到最佳额度账号")

                Button(action: onAddAccount) {
                    Image(systemName: "plus.circle")
                }
                .modifier(GlassButtonCompat())
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityLabel("添加 Muse 账号")

                Button(action: onShowGlobalSettings) {
                    Image(systemName: "gearshape")
                }
                .modifier(GlassButtonCompat())
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityLabel("全局设置")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: AccountDrawerView.drawerWidth)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .onAppear {
            accountStore.refreshAllLoginStatus()
            quotaStore.refreshStaleUsage()
        }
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
                VStack(alignment: .leading, spacing: 6) {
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
                    quotaBar(for: account, loggedIn: loggedIn)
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

    /// Two fixed-width quota bars at the bottom of the row: weekly (周,
    /// Muse Switcher single-bar rule — see UsageQuotaSnapshot.barDisplay)
    /// and permanent top-up (永). Logged out: "未登录", no bar.
    /// No data yet: syncing placeholder + "同步额度中…". A snapshot with
    /// no usable percent: "额度未知".
    @ViewBuilder
    private func quotaBar(for account: Account, loggedIn: Bool) -> some View {
        if !loggedIn {
            Text("未登录")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } else if let snapshot = quotaStore.snapshots[account.id],
                  let display = snapshot.barDisplay {
            VStack(alignment: .leading, spacing: 3) {
                quotaLine(tag: "周", label: "已用\(display.pct)%", pct: display.pct,
                          color: UsageQuota.color(for: display.pct))
                if let extra = snapshot.extraQuotaLabel {
                    let pct = snapshot.topupUsedPct.map { Int($0.rounded()) } ?? 0
                    quotaLine(tag: "永", label: extra, pct: pct,
                              color: snapshot.topupUsedPct.map { UsageQuota.color(for: Int($0.rounded())) } ?? .blue,
                              fillBar: snapshot.topupUsedPct != nil)
                }
            }
        } else if quotaStore.snapshots[account.id] != nil {
            Text("额度未知")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } else if let failure = quotaStore.failures[account.id] {
            // No snapshot and the probe failed: show the classified
            // reason (and a short diagnostic line) instead of an endless
            // "同步额度中…". Tapping retries immediately, bypassing the
            // 3-minute failure throttle. The Button wins over the row's
            // tap-to-switch gesture, same as the chevron.
            Button { quotaStore.retryUsage(for: account) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                        Text("额度读取失败（\(failure.reason)）· 点我重试")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let detail = failure.detail {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .buttonStyle(.plain)
        } else {
            HStack(spacing: 6) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.2))
                        Capsule()
                            .fill(Color.secondary.opacity(0.45))
                            .frame(width: geo.size.width * 0.45)
                    }
                }
                .frame(height: 3)
                Text("同步额度中…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func quotaLine(tag: String, label: String, pct: Int, color: Color,
                           fillBar: Bool = true) -> some View {
        HStack(spacing: 6) {
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                if fillBar {
                    Capsule()
                        .fill(color)
                        .frame(width: max(84 * CGFloat(pct) / 100, pct > 0 ? 3 : 0))
                }
            }
            .frame(width: 84, height: 3)
            HStack(spacing: 3) {
                Text(tag)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var lastUpdatedText: String {
        guard let at = taskBoard.lastUpdatedAt else { return "等待任务事件…" }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return "最后更新于 \(formatter.string(from: at))"
    }

    private func statusBadge(_ status: TaskBoardStore.Status) -> some View {
        let label: String
        let color: Color
        switch status {
        case .running:
            label = "进行中"
            color = .blue
        case .review:
            label = "待审核"
            color = .orange
        case .done:
            label = "已完成"
            color = .green
        }
        return Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
    }

    private func accountName(for id: UUID) -> String {
        accountStore.accounts.first { $0.id == id }?.name ?? "已移除账号"
    }

    @ViewBuilder
    private var tasksList: some View {
        // Glass list: every row transparent, see glassListRow().
        List {
            if settings.taskPanelEnabled {
                Section("跨账号简报（前台版）") {
                    Text(lastUpdatedText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .glassListRow()
                    if taskBoard.cards.isEmpty {
                        Text("暂无进行中的任务（前台轮询中）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .glassListRow()
                    } else {
                        ForEach(taskBoard.cards) { card in
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        statusBadge(card.status)
                                        Text(accountName(for: card.accountID))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Text(card.title.isEmpty ? "未命名任务" : card.title)
                                        .font(.headline)
                                        .lineLimit(2)
                                    Text(card.summary.isEmpty ? "暂无摘要" : card.summary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Spacer(minLength: 0)
                                Button {
                                    taskBoard.remove(card.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                // Consume the tap here so the row's onTapGesture
                                // does not switch accounts when removing a card.
                                .onTapGesture {}
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                guard let account = accountStore.accounts.first(where: { $0.id == card.accountID }) else { return }
                                onSelect(account)
                                onClose()
                            }
                            .glassListRow()
                        }
                    }
                }
                Text("iOS 上只在前台轮询，后台账号不更新；任务完成提示音同理。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .glassListRow()
            } else {
                Section {
                    Text("主任务面板未开启。")
                        .glassListRow()
                    Button("去全局设置开启") { onShowGlobalSettings() }
                        .glassListRow()
                } footer: {
                    Text("开启后显示各账号进行中/待审核/已完成任务，点击卡片直达账号。")
                }
            }
        }
        .glassList()
    }
}
