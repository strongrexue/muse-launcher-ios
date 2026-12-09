import SwiftUI
import WebKit

/// Full-screen browser. The launcher's own top and bottom bars are gone.
/// Account management lives in the left glass drawer (swipe right from
/// the left edge to open).
/// New account -> https://muse.ai/ (the login page for an empty store).
/// Existing account -> its last page, restored from `Account.lastURL`.
///
/// Safe area: the web view does NOT ignore the top safe area. The old
/// `.ignoresSafeArea()` pushed Muse's own top bar under the iOS status
/// bar, so the top of the page was cut off. The drawer dim layer still
/// covers the whole screen; the drawer itself sits below the status bar
/// via its own top padding.
///
/// Switching: one WKWebView per account is kept alive in WebViewPool.
/// Switching is a show/hide, not a rebuild + reload, so it is instant
/// and keeps scroll position and in-progress work. (Old code used
/// `.id(account.storeID)` on a single WebViewContainer, which recreated
/// and reloaded the whole page on every switch.)
struct BrowserView: View {
    @ObservedObject var accountStore: AccountStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var webViewPool: WebViewPool
    @ObservedObject var quotaStore: QuotaStore
    @ObservedObject var taskNotificationCenter: TaskNotificationCenter
    let accountID: UUID
    /// 池子的共享加载状态（加载失败时弹错误卡片要直接监听它）。
    @ObservedObject private var poolState: WebViewState

    init(accountStore: AccountStore, settings: AppSettings, webViewPool: WebViewPool, quotaStore: QuotaStore, taskNotificationCenter: TaskNotificationCenter, accountID: UUID) {
        self.accountStore = accountStore
        self.settings = settings
        self.webViewPool = webViewPool
        self.quotaStore = quotaStore
        self.taskNotificationCenter = taskNotificationCenter
        self.accountID = accountID
        self._poolState = ObservedObject(wrappedValue: webViewPool.state)
    }

    @State private var showDrawer = false
    @State private var toast: String?
    @State private var accountToDelete: Account?
    @State private var showDeleteConfirm = false
    @State private var configAccount: Account?
    @State private var showGlobalSettings = false

    private var account: Account? {
        accountStore.accounts.first { $0.id == accountID }
    }

    var body: some View {
        Group {
            if let account {
                ZStack(alignment: .leading) {
                    // Offscreen host for the quota probe web views (see
                    // ProbeHostView): probe web views must be in a live
                    // window or WebKit never lays them out.
                    ProbeHostView(quotaStore: quotaStore)
                        .frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                    PooledWebView(
                        pool: webViewPool,
                        account: account,
                        onURLChange: { id, url in
                            accountStore.updateLastURL(id, url: url)
                            taskNotificationCenter.updateCurrentURL(url)
                            if url.contains("muse.ai") {
                                accountStore.refreshLoginStatus(for: account)
                            }
                        },
                        onDownload: { message in showToast(message) }
                    )
                    // No .ignoresSafeArea() here: top safe area is respected.

                    // 主框加载失败时的错误卡片（以前是静默白屏）。在抽屉
                    // 下面，抽屉照常能打开切账号。
                    if let loadError = poolState.loadError,
                       poolState.loadErrorAccountID == accountID {
                        Color.black.opacity(0.35).ignoresSafeArea()
                        VStack(spacing: 14) {
                            Image(systemName: "wifi.exclamationmark")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text(loadError)
                                .font(.subheadline)
                                .multilineTextAlignment(.center)
                            if webViewPool.isVPNActive {
                                Text("当前 VPN 已开启：如果账号配了家里代理，可能是 VPN 出口连不上代理地址。")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            Button("重试") {
                                webViewPool.reload(for: accountID)
                            }
                            .modifier(GlassButtonCompat())
                            if account.proxy != nil {
                                Button("不用代理打开") {
                                    webViewPool.bypassProxy(for: accountID)
                                }
                                .modifier(GlassButtonCompat())
                            }
                            if webViewPool.isVPNActive {
                                Text("也可以在 Shadowrocket 里加一条直连规则（代理域名 v2.456090.com 走直连），VPN 开着也能走账号自己的代理。")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                        }
                        .padding(24)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                        .padding(.horizontal, 32)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                    // No floating native buttons any more. The + menu Take
                    // Photo works now that the privacy keys reach the built
                    // app, and the Muse web composer shows its own mic
                    // button in the dialog once mic permission is granted
                    // (verified on device 2026-12-08). The native camera /
                    // dictation code stays in the repo as a fallback, but
                    // nothing on screen floats over the web page any more.

                    // Left-edge drag zone: swipe right to open the drawer.
                    // Muse is a SPA and rarely pushes WK back/forward history,
                    // so in practice this does not fight web back navigation.
                    if !showDrawer {
                        Color.clear
                            .frame(width: 24)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 12)
                                    .onEnded { value in
                                        if value.translation.width > 40 {
                                            withAnimation(.easeOut(duration: 0.25)) {
                                                showDrawer = true
                                            }
                                        }
                                    }
                            )
                    }

                    if showDrawer {
                        Color.black.opacity(0.25)
                            .ignoresSafeArea()
                            .onTapGesture {
                                withAnimation(.easeOut(duration: 0.25)) {
                                    showDrawer = false
                                }
                            }
                        AccountDrawerView(
                            accountStore: accountStore,
                            settings: settings,
                            quotaStore: quotaStore,
                            currentAccountID: accountID,
                            onSelect: { selected in
                                showDrawer = false
                                if selected.id != accountID {
                                    accountStore.lastOpenedAccountID = selected.id
                                }
                            },
                            onBestQuota: { carryContext in
                                showDrawer = false
                                Task { @MainActor in
                                    await switchToBestQuota(carryContext: carryContext)
                                }
                            },
                            onRequestDelete: { target in
                                accountToDelete = target
                                showDeleteConfirm = true
                            },
                            onConfigure: { target in
                                configAccount = target
                            },
                            onAddAccount: {
                                let new = accountStore.addAccount(name: "新账号 \(accountStore.accounts.count + 1)")
                                accountStore.lastOpenedAccountID = new.id
                                showDrawer = false
                            },
                            onShowGlobalSettings: { showGlobalSettings = true },
                            onClose: {
                                withAnimation(.easeOut(duration: 0.25)) {
                                    showDrawer = false
                                }
                            }
                        )
                        .gesture(
                            DragGesture(minimumDistance: 12)
                                .onEnded { value in
                                    if value.translation.width < -40 {
                                        withAnimation(.easeOut(duration: 0.25)) {
                                            showDrawer = false
                                        }
                                    }
                                }
                        )
                        .transition(.move(edge: .leading))
                    }
                }
            } else {
                ContentUnavailableView("账号不存在", systemImage: "person.crop.circle.badge.questionmark")
            }
        }
        .navigationBarHidden(true)
        .sheet(item: $configAccount) { target in
            NavigationStack {
                AccountConfigView(accountStore: accountStore, account: target)
            }
            // Sheets live in their own view-controller hierarchy, so the
            // .preferredColorScheme on ContentView never reaches them:
            // toggling the theme left the sheet on the old scheme until
            // it was dismissed and reopened. Apply it inside the sheet
            // itself so it follows the toggle in real time.
            .preferredColorScheme(settings.colorScheme)
            .glassSheet()
        }
        .sheet(isPresented: $showGlobalSettings) {
            NavigationStack {
                GlobalSettingsView(settings: settings, taskNotificationCenter: taskNotificationCenter)
            }
            .preferredColorScheme(settings.colorScheme)
            .glassSheet()
        }
        .alert("删除账号", isPresented: $showDeleteConfirm, presenting: accountToDelete) { target in
            Button("删除", role: .destructive) {
                deleteAccount(target)
            }
            Button("取消", role: .cancel) { accountToDelete = nil }
        } message: { target in
            Text("删除「\(target.name)」及其登录数据？此操作不可撤销。")
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.footnote)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.primary.opacity(0.15), lineWidth: 1))
                    .foregroundStyle(.primary)
                    .padding(.bottom, 20)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut, value: toast)
        .onAppear {
            accountStore.refreshAllLoginStatus()
            webViewPool.setAutoApprove(level: settings.autoApproveLevel, currentAccountID: accountID)
            webViewPool.setTaskProbe(enabled: settings.systemNotificationsEnabled || settings.taskCompleteSoundEnabled)
            taskNotificationCenter.setCurrentAccount(accountID, url: account?.lastURL ?? "")
            quotaStore.startRefreshTimer()
            quotaStore.refreshStaleUsage()
            // A pending Continue handoff (set by the previous account's
            // view before it switched here): show the notice, or inject
            // the carried context once this page is ready.
            if let notice = webViewPool.pendingNotice, notice.accountID == accountID {
                webViewPool.pendingNotice = nil
                showToast(notice.message)
            }
            if let handoff = webViewPool.pendingHandoff, handoff.accountID == accountID {
                webViewPool.pendingHandoff = nil
                Task { @MainActor in
                    let injected = await waitAndInjectComposer(context: handoff.context, into: accountID)
                    showToast(injected
                        ? "上下文已填入输入框"
                        : "上下文未能填入（页面未就绪）")
                }
            }
        }
        .onChange(of: settings.autoApproveLevel) { _, level in
            webViewPool.setAutoApprove(level: level, currentAccountID: accountID)
        }
        .onChange(of: settings.systemNotificationsEnabled) { _, enabled in
            webViewPool.setTaskProbe(enabled: enabled || settings.taskCompleteSoundEnabled)
            if !enabled { taskNotificationCenter.cancelAll() }
        }
        .onChange(of: settings.taskCompleteSoundEnabled) { _, _ in
            webViewPool.setTaskProbe(enabled: settings.systemNotificationsEnabled || settings.taskCompleteSoundEnabled)
        }
        .onChange(of: accountID) { _, id in
            webViewPool.setAutoApprove(level: settings.autoApproveLevel, currentAccountID: id)
            taskNotificationCenter.setCurrentAccount(id, url: accountStore.accounts.first { $0.id == id }?.lastURL ?? "")
            quotaStore.refreshStaleUsage()
        }
        .onChange(of: account?.proxy) { _, _ in
            // Proxy changed: drop the cached view so the next render
            // recreates it with the new proxy (WebKit only applies a
            // proxy to content processes created after the write).
            // 之前手动点的「不用代理打开」也失效，新代理值得再试一次。
            webViewPool.clearProxyBypass(for: accountID)
            webViewPool.remove(for: accountID)
        }
    }

    /// Switch to the account with the most remaining quota (Best Quota).
    /// With carryContext, the current account's recent conversation is
    /// exported first; the target view injects it into the composer once
    /// its page loads (via the pool's pendingHandoff, because this view
    /// is replaced by the switch). A failed or empty export never blocks
    /// the switch: the target view is told plainly instead.
    private func switchToBestQuota(carryContext: Bool) async {
        guard let best = quotaStore.bestQuotaAccount() else {
            showToast("暂无额度数据，无法判断最佳账号")
            return
        }
        if best.id == accountID {
            showToast("当前账号已是额度最充裕的账号")
            return
        }
        if carryContext {
            let context = await webViewPool.exportConversation(from: accountID)
            if let context, !context.isEmpty {
                webViewPool.pendingHandoff = (accountID: best.id, context: context)
            } else {
                webViewPool.pendingNotice = (accountID: best.id, message: "已切换到「\(best.name)」：当前对话无可携带的上下文")
            }
        }
        accountStore.lastOpenedAccountID = best.id
    }

    /// Wait for the target account's page to finish loading, then inject
    /// the carried context into its composer. Returns true when the page
    /// reported the composer was set. Up to 30s; a page that never
    /// becomes ready is a failure, never faked as success.
    private func waitAndInjectComposer(context: String, into accountID: UUID) async -> Bool {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if let view = webViewPool.webViewIfExists(for: accountID), !view.isLoading,
               let url = view.url?.absoluteString, url.contains("muse.ai") {
                return await webViewPool.injectComposer(text: context, into: accountID)
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return false
    }

    private func deleteAccount(_ target: Account) {
        accountToDelete = nil
        let storeID = target.storeID
        webViewPool.remove(for: target.id)
        quotaStore.remove(target.id)
        taskNotificationCenter.cancelForAccount(target.id)
        accountStore.removeAccount(target)
        WebViewContainer.removeStore(for: storeID) { error in
            if error != nil {
                DispatchQueue.main.async { showToast("账号已删除，但清理浏览器数据失败") }
            }
        }
        if accountStore.accounts.isEmpty {
            let new = accountStore.addAccount(name: "账号 1")
            accountStore.lastOpenedAccountID = new.id
        } else if accountStore.lastOpenedAccountID == nil {
            accountStore.lastOpenedAccountID = accountStore.accounts[0].id
        }
    }

    private func showToast(_ message: String) {
        toast = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if toast == message { toast = nil }
        }
    }
}

/// Offscreen host for the quota probe web views. The probe WKWebViews
/// are added here as 1024x768 subviews at an offscreen origin, so they
/// are in a live window (WebKit lays them out and runs their JS) while
/// never being visible. A probe web view that was never in a window has
/// no layout viewport, so the probe's isVisible() check failed for every
/// element and the probe stalled forever.
private struct ProbeHostView: UIViewRepresentable {
    let quotaStore: QuotaStore

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.isUserInteractionEnabled = false
        quotaStore.setProbeHostView(view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}
