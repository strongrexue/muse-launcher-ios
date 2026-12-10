import Foundation
import SwiftUI
import WebKit

/// One failed quota probe attempt, shown in the sheet row. `detail` is
/// a short diagnostic (last probe state, or a page-text excerpt capped
/// at ~120 chars) — never the full page text.
struct QuotaFailure {
    /// Short classified reason, e.g. "页面加载超时", "探针超时（no-menu-entry）".
    var reason: String
    var detail: String?
    var failedAt: Date
}

/// Per-account quota state: snapshots, refresh throttling, the hidden probe
/// web views, and the Best Quota pick. @MainActor: WKWebView is main-thread
/// only, and the sheet reads `snapshots` directly.
///
/// Refresh triggers (all call refreshStaleUsage, which is throttled by the
/// cache): sheet appear, account switch, navigation complete, login-status
/// change, and a 1-minute foreground timer. Only logged-in accounts are
/// probed, current account first. A probe is a transient hidden WKWebView
/// in an ephemeral data store that copies only the account's login cookie
/// (so site state it touches cannot leak into the visible page) with the
/// same proxy config; it loads muse.ai, steps the Usage probe through
/// Settings → Usage, parses the dialog text, and is released again.
@MainActor
final class QuotaStore: ObservableObject {
    /// Latest quota snapshot per account id. The sheet re-renders when
    /// this changes. No entry = no data yet (the sheet shows the syncing
    /// placeholder); a failed probe keeps the old snapshot.
    @Published private(set) var snapshots: [UUID: UsageQuotaSnapshot] = [:]

    private let accountStore: AccountStore
    private let webViewPool: WebViewPool
    private let cache = UsageQuotaCache()
    private var refreshTimer: Timer?
    private var activeProbes: [UUID: WKWebView] = [:]
    private var sweepRunning = false

    /// Last failed probe attempt per account, surfaced in the sheet so
    /// the user sees a reason (and a retry) instead of an endless
    /// "同步额度中…". A failure never clears an old snapshot.
    @Published private(set) var failures: [UUID: QuotaFailure] = [:]

    /// Offscreen host for the probe web views, inserted into the
    /// BrowserView hierarchy. A WKWebView that was never in a window has
    /// no layout viewport: the probe's isVisible() check then fails for
    /// every element, so it can never find the menu or the dialog and
    /// stalls until its 45s deadline on every attempt (this is why the
    /// drawer showed "同步额度中…" forever). The host is owned by the
    /// SwiftUI hierarchy; the store only keeps a weak reference.
    private weak var probeHostView: UIView?

    /// Called by the BrowserView's ProbeHostView when its UIView is
    /// created (and again if the hierarchy is rebuilt).
    func setProbeHostView(_ view: UIView?) {
        probeHostView = view
    }

    init(accountStore: AccountStore, webViewPool: WebViewPool) {
        self.accountStore = accountStore
        self.webViewPool = webViewPool
    }

    /// Start the 1-minute foreground refresh timer. Called once from the
    /// browser view's onAppear; starting twice is a no-op. The cache
    /// throttle makes each tick cheap when nothing is due.
    func startRefreshTimer() {
        guard refreshTimer == nil else { return }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshStaleUsage() }
        }
    }

    /// Refresh every logged-in account whose cache says it is due.
    /// Re-entrant calls while a sweep is running are dropped; the next
    /// timer tick or trigger picks the account up.
    func refreshStaleUsage() {
        guard !sweepRunning else { return }
        sweepRunning = true
        Task {
            await runSweep()
            sweepRunning = false
        }
    }

    /// Manual retry from the sheet: bypasses the 3-minute failure
    /// throttle and runs the probe immediately. The failure entry is
    /// cleared first so the row shows "同步额度中…" while it runs.
    func retryUsage(for account: Account) {
        failures.removeValue(forKey: account.id)
        Task { await refreshUsage(for: account, force: true) }
    }

    private func runSweep() async {
        let now = Date()
        let currentID = accountStore.lastOpenedAccountID
        let accounts = accountStore.accounts.sorted { lhs, rhs in
            (lhs.id == currentID) && (rhs.id != currentID)
        }
        for account in accounts {
            guard accountStore.loginStatus[account.id] == true else { continue }
            guard cache.shouldRefresh(account.id, now: now) else { continue }
            await refreshUsage(for: account)
        }
    }

    private func refreshUsage(for account: Account, force: Bool = false) async {
        let now = Date()
        guard force || cache.shouldRefresh(account.id, now: now) else { return }
        // One probe per account at a time.
        guard activeProbes[account.id] == nil else { return }

        // Isolated store: same login cookie, but a separate localStorage /
        // IndexedDB from the visible page. The probe's simulated clicks write
        // UI state (e.g. muse.ai's AI-character panel); sharing the account's
        // store made the visible page follow that and pop the panel after a
        // quota sync. Login is cookie-based (`hatch_sess`) and quota text is
        // read from the dialog DOM, so nothing else needs to carry over.
        let store = await isolatedProbeStore(for: account)
        // The await above suspends the MainActor while WebKit copies
        // cookies. retryUsage can start another probe in that window; re-check
        // so only one probe per account is ever registered.
        guard activeProbes[account.id] == nil else { return }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        // Offscreen but in a live window (see probeHostView): a probe web
        // view that was never in a window has no layout viewport, so the
        // probe's isVisible() fails for every element and it stalls.
        let probeView = WKWebView(frame: CGRect(x: -2000, y: -2000, width: 1024, height: 768), configuration: configuration)
        probeView.customUserAgent = WebViewContainer.mobileUserAgent
        let waiter = ProbeLoadWaiter()
        probeView.navigationDelegate = waiter
        activeProbes[account.id] = probeView
        probeHostView?.addSubview(probeView)
        defer {
            probeView.removeFromSuperview()
            activeProbes.removeValue(forKey: account.id)
        }

        probeView.load(URLRequest(url: URL(string: "https://muse.ai/")!))
        let loaded = await waitForLoad(waiter, timeoutSeconds: 30)
        guard loaded else {
            cache.recordFailure(account.id, now: Date())
            if let error = waiter.lastError {
                failures[account.id] = QuotaFailure(
                    reason: "页面加载失败",
                    detail: String(error.localizedDescription.prefix(80)),
                    failedAt: Date())
            } else {
                failures[account.id] = QuotaFailure(reason: "页面加载超时（30秒）", detail: nil, failedAt: Date())
            }
            return
        }
        let deadline = Date().addingTimeInterval(TimeInterval(UsageQuotaProbe.maxWaitMs) / 1000)
        var lastState: String?
        var lastDetail: String?
        while Date() < deadline {
            let stepResult = await evaluateStep(probeView)
            guard stepResult.completed else {
                cache.recordFailure(account.id, now: Date())
                failures[account.id] = QuotaFailure(
                    reason: "探针无响应",
                    detail: lastProbeDetail(state: lastState, detail: lastDetail),
                    failedAt: Date())
                return
            }
            if let step = UsageQuotaProbe.tryParseStepResult(stepResult.raw) {
                lastState = step.stateLabel
                lastDetail = step.detail
                if step.state == .ready, let text = step.text {
                    if let snapshot = UsageQuota.tryParsePageText(text, fetchedAt: Date()) {
                        cache.recordSuccess(account.id, snapshot: snapshot)
                        snapshots[account.id] = snapshot
                        failures.removeValue(forKey: account.id)
                    } else {
                        cache.recordFailure(account.id, now: Date())
                        failures[account.id] = QuotaFailure(
                            reason: "页面未识别",
                            detail: "页面 \(text.count) 字，摘录：\(pageExcerpt(text))",
                            failedAt: Date())
                    }
                    return
                }
            } else {
                lastState = "unknown"
                lastDetail = "script-result-invalid"
            }
            try? await Task.sleep(nanoseconds: UInt64(UsageQuotaProbe.pollIntervalMs) * 1_000_000)
        }
        cache.recordFailure(account.id, now: Date())
        failures[account.id] = QuotaFailure(
            reason: "探针超时",
            detail: lastProbeDetail(state: lastState, detail: lastDetail),
            failedAt: Date())
    }

    /// An ephemeral store carrying only the account's `hatch_sess` login
    /// cookie. Login is cookie-based (AccountStore.refreshLoginStatus), and
    /// quota is read from the Settings → Usage dialog DOM — neither needs
    /// the account store's localStorage/IndexedDB. Keeping those separate
    /// stops the probe's simulated clicks from flipping UI state on the
    /// visible page (muse.ai's AI-character panel popping up after sync).
    private func isolatedProbeStore(for account: Account) async -> WKWebsiteDataStore {
        let source = WKWebsiteDataStore(forIdentifier: account.storeID)
        let isolated = WKWebsiteDataStore.nonPersistent()
        await copyLoginCookie(from: source, to: isolated)
        // Per-account proxy, same rule as the pooled web view: skip when the
        // user chose "不用代理打开" for this account.
        if !webViewPool.isProxyBypassed(for: account.id),
           let proxy = account.proxy, proxy.isValid,
           let config = WebViewPool.proxyConfiguration(for: proxy, accountID: account.id) {
            isolated.proxyConfigurations = [config]
        }
        return isolated
    }

    /// Copy only `hatch_sess` from the account store into the ephemeral one.
    /// Both WebKit callbacks run off the MainActor, so all cookie work stays
    /// inside them and the continuation only carries Void. The bridge is
    /// @unchecked Sendable: it holds the two data stores across the callbacks
    /// but is never mutated, and resume happens after every setCookie call.
    private func copyLoginCookie(from source: WKWebsiteDataStore, to target: WKWebsiteDataStore) async {
        let bridge = CookieBridge(source: source, target: target)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            bridge.source.httpCookieStore.getAllCookies { cookies in
                let loginCookies = cookies.filter { $0.name == "hatch_sess" }
                guard !loginCookies.isEmpty else {
                    continuation.resume()
                    return
                }
                let group = DispatchGroup()
                for cookie in loginCookies {
                    group.enter()
                    bridge.target.httpCookieStore.setCookie(cookie) { group.leave() }
                }
                group.notify(queue: .main) { continuation.resume() }
            }
        }
    }

    private func waitForLoad(_ waiter: ProbeLoadWaiter, timeoutSeconds: TimeInterval) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { await waiter.waitForLoad() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await MainActor.run { waiter.cancel() }
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
    }

    /// One probe step with a hard timeout. A suspended content process
    /// can leave evaluateJavaScript hanging forever, which used to wedge
    /// the whole sweep (sweepRunning never cleared, every later refresh
    /// dropped). Returns completed=false on timeout; the raw value is
    /// only meaningful when completed is true.
    ///
    /// The JS call runs in an explicit @MainActor Task raced against a
    /// timeout Task that cancels it. It must NOT run inside a
    /// withTaskGroup child task: those closures are @Sendable and
    /// concurrent, and Swift 6 region isolation rejects sending the
    /// script string to the MainActor-isolated evaluateJavaScript
    /// (it bridges the String to Objective-C, which the checker treats
    /// as a cross-isolation data race).
    ///
    /// The step script always returns a JSON *String* (see result() in
    /// UsageQuotaProbe), so the Task's Success is narrowed to String? —
    /// Any? is not Sendable and Swift 6 rejects it crossing the actor
    /// boundary via Task.value / cancellation.
    private func evaluateStep(_ view: WKWebView, timeoutSeconds: TimeInterval = 10) async -> (completed: Bool, raw: String?) {
        let jsTask = Task { @MainActor in
            do {
                return try await view.evaluateJavaScript(UsageQuotaProbe.stepScript) as? String
            } catch {
                return nil as String?
            }
        }
        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
            jsTask.cancel()
        }
        let raw = await jsTask.value
        timeoutTask.cancel()
        return (!jsTask.isCancelled, raw)
    }

    /// The most informative probe diagnostic: the step's own detail
    /// (e.g. "no-menu-entry") first, else the last state name.
    private func lastProbeDetail(state: String?, detail: String?) -> String {
        if let detail, !detail.isEmpty { return detail }
        if let state { return "最后一步：\(state)" }
        return "未开始"
    }

    /// Short excerpt of page text for failure diagnostics: whitespace
    /// collapsed, capped at ~120 chars. Never the full page text.
    private func pageExcerpt(_ text: String) -> String {
        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return String(collapsed.prefix(120))
    }

    /// Drop an account's quota state (account deleted). Cancels nothing in
    /// flight — a probe for a deleted account just records into a cache
    /// entry that is removed here, and its snapshot is gone too.
    func remove(_ accountID: UUID) {
        cache.remove(accountID)
        snapshots.removeValue(forKey: accountID)
        failures.removeValue(forKey: accountID)
    }

    // MARK: - Best Quota

    /// The logged-in account with the most remaining quota, excluding the
    /// given account. Scoring is Muse Switcher's bestQuotaAccount rule
    /// (base quota preferred, extra quota fallback):
    /// tier 0 = base available (weekly < 99%), tier 1 = base full but extra
    /// available, tier 2 = both full. Lower tier wins; inside a tier the
    /// lower used percent wins. Accounts with no quota data are not
    /// candidates at all — the caller disables the button when this is nil.
    func bestQuotaAccount(excluding excludedID: UUID? = nil) -> Account? {
        let candidates = accountStore.accounts.filter { account in
            account.id != excludedID
                && accountStore.loginStatus[account.id] == true
                && snapshots[account.id] != nil
        }
        guard !candidates.isEmpty else { return nil }
        func score(_ account: Account) -> (Int, Double, Double) {
            guard let snap = snapshots[account.id] else { return (3, 50, 50) }
            if let plan = snap.plan,
               plan.range(of: "无限", options: .caseInsensitive) != nil
                || plan.range(of: "unlimited", options: .caseInsensitive) != nil {
                return (0, 0, 0)
            }
            if let weekly = snap.weeklyUsedPct {
                if weekly < UsageQuota.baseFullThreshold {
                    return (0, weekly, snap.topupUsedPct ?? 50)
                }
                if let extra = snap.topupUsedPct, extra < UsageQuota.baseFullThreshold {
                    return (1, extra, 100)
                }
                return (2, 100, 100)
            }
            if let extra = snap.topupUsedPct {
                return extra < UsageQuota.baseFullThreshold ? (1, extra, 100) : (2, 100, 100)
            }
            return (1, 50, 50)
        }
        return candidates.min { score($0) < score($1) }
    }
}

/// Holds the two data stores across WebKit's cookie callbacks. Both stores
/// are immutable here; @unchecked Sendable is only needed because the
/// callbacks are escaping and Swift 6 cannot prove that. See
/// QuotaStore.copyLoginCookie.
private struct CookieBridge: @unchecked Sendable {
    let source: WKWebsiteDataStore
    let target: WKWebsiteDataStore
}

/// Waits for one WKWebView navigation to finish (or fail). The probe only
/// starts stepping once muse.ai has loaded; a navigation failure (proxy
/// auth, network) fails fast instead of burning the whole 45s step budget.
private final class ProbeLoadWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Bool, Never>?
    /// The navigation error when the load failed (nil on timeout).
    var lastError: Error?

    func waitForLoad() async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            self.continuation = continuation
        }
    }

    /// Give up waiting (timeout): resume with false so the waiting task
    /// does not leak its continuation.
    func cancel() {
        resume(false)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        resume(true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        lastError = error
        resume(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        lastError = error
        resume(false)
    }

    private func resume(_ success: Bool) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: success)
    }
}
