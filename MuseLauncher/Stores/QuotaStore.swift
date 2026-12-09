import Foundation
import SwiftUI
import WebKit

/// Per-account quota state: snapshots, refresh throttling, the hidden probe
/// web views, and the Best Quota pick. @MainActor: WKWebView is main-thread
/// only, and the drawer reads `snapshots` directly.
///
/// Refresh triggers (all call refreshStaleUsage, which is throttled by the
/// cache): drawer appear, account switch, navigation complete, login-status
/// change, and a 1-minute foreground timer. Only logged-in accounts are
/// probed, current account first. A probe is a transient hidden WKWebView
/// in the same data store as the account (so cookies/login carry over) with
/// the same proxy config; it loads muse.ai, steps the Usage probe through
/// Settings → Usage, parses the dialog text, and is released again.
@MainActor
final class QuotaStore: ObservableObject {
    /// Latest quota snapshot per account id. The drawer re-renders when
    /// this changes. No entry = no data yet (the drawer shows the syncing
    /// placeholder); a failed probe keeps the old snapshot.
    @Published private(set) var snapshots: [UUID: UsageQuotaSnapshot] = [:]

    private let accountStore: AccountStore
    private let webViewPool: WebViewPool
    private let cache = UsageQuotaCache()
    private var refreshTimer: Timer?
    private var activeProbes: [UUID: WKWebView] = [:]
    private var sweepRunning = false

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

    private func refreshUsage(for account: Account) async {
        let now = Date()
        guard cache.shouldRefresh(account.id, now: now) else { return }
        // One probe per account at a time.
        guard activeProbes[account.id] == nil else { return }

        let store = WKWebsiteDataStore(forIdentifier: account.storeID)
        // Per-account proxy, same rule as the pooled web view: skip when the
        // user chose "不用代理打开" for this account.
        if !webViewPool.isProxyBypassed(for: account.id),
           let proxy = account.proxy, proxy.isValid,
           let config = WebViewPool.proxyConfiguration(for: proxy, accountID: account.id) {
            store.proxyConfigurations = [config]
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        let probeView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration)
        probeView.customUserAgent = WebViewContainer.mobileUserAgent
        let waiter = ProbeLoadWaiter()
        probeView.navigationDelegate = waiter
        activeProbes[account.id] = probeView
        defer { activeProbes.removeValue(forKey: account.id) }

        probeView.load(URLRequest(url: URL(string: "https://muse.ai/")!))
        let loaded = await waitForLoad(waiter, timeoutSeconds: 30)
        guard loaded else {
            cache.recordFailure(account.id, now: Date())
            return
        }
        let deadline = Date().addingTimeInterval(TimeInterval(UsageQuotaProbe.maxWaitMs) / 1000)
        while Date() < deadline {
            let raw: Any?
            do {
                raw = try await probeView.evaluateJavaScript(UsageQuotaProbe.stepScript)
            } catch {
                raw = nil
            }
            if let step = UsageQuotaProbe.tryParseStepResult(raw), step.state == .ready, let text = step.text {
                if let snapshot = UsageQuota.tryParsePageText(text, fetchedAt: Date()) {
                    cache.recordSuccess(account.id, snapshot: snapshot)
                    snapshots[account.id] = snapshot
                } else {
                    cache.recordFailure(account.id, now: Date())
                }
                return
            }
            try? await Task.sleep(nanoseconds: UInt64(UsageQuotaProbe.pollIntervalMs) * 1_000_000)
        }
        cache.recordFailure(account.id, now: Date())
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

    /// Drop an account's quota state (account deleted). Cancels nothing in
    /// flight — a probe for a deleted account just records into a cache
    /// entry that is removed here, and its snapshot is gone too.
    func remove(_ accountID: UUID) {
        cache.remove(accountID)
        snapshots.removeValue(forKey: accountID)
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

/// Waits for one WKWebView navigation to finish (or fail). The probe only
/// starts stepping once muse.ai has loaded; a navigation failure (proxy
/// auth, network) fails fast instead of burning the whole 45s step budget.
private final class ProbeLoadWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Bool, Never>?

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
        resume(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        resume(false)
    }

    private func resume(_ success: Bool) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: success)
    }
}
