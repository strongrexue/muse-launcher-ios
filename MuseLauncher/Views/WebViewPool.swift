import CFNetwork
import Foundation
import Network
import SwiftUI
import WebKit

/// Shared loading / URL state for whichever account's web view is on screen.
/// The pool owns one WKWebView per account and keeps it alive across
/// switches, so switching accounts is a show/hide, not a rebuild + reload.
/// Trade-off, stated plainly: each kept web view costs memory (roughly one
/// Muse tab each). With 5 accounts that is noticeable but it is what fast
/// switching costs; Android keeps the same set alive.
@MainActor
final class WebViewState: ObservableObject {
    @Published var isLoading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var currentURLString = ""
    /// 主框加载失败时的可读错误（nil = 正常）。子框（iframe）失败不进这里。
    @Published var loadError: String?
    /// loadError 属于哪个账号（state 是各账号共用的，换账号后不串台）。
    @Published var loadErrorAccountID: UUID?
}

final class PoolCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, WKScriptMessageHandler {
    let accountID: UUID
    weak var state: WebViewState?
    var onURLChange: ((UUID, String) -> Void)?
    var onDownload: ((String) -> Void)?
    /// Task-probe event from the page (started / progress / review /
    /// completed). Set by the pool; the pool forwards it to the
    /// TaskNotificationCenter.
    var onTaskEvent: ((UUID, TaskProbe.ParsedTaskEvent) -> Void)?
    /// Whether the task probe is running in this web view (notifications
    /// and/or the completion sound are on). Synced on page finish, like
    /// the auto-approve script.
    var taskProbeEnabled = false
    weak var webView: WKWebView?
    /// 最近一次主框导航的 URL：用来在失败时区分主框和子框（iframe）。
    var pendingMainFrameURL: URL?

    init(accountID: UUID, state: WebViewState) {
        self.accountID = accountID
        self.state = state
    }

    /// Blob-download bridge: the page's JS posts {filename, dataUrl} here
    /// (see downloadBridgeScript). Decode the base64 and save it to
    /// Documents, the same place attachment downloads go.
    /// Task-probe events arrive on "museTask" as a JSON string (see
    /// TaskProbe); they are parsed and forwarded, never executed.
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "museTask" {
            guard let raw = message.body as? String,
                  let event = TaskProbe.parseEventJson(raw) else { return }
            onTaskEvent?(accountID, event)
            return
        }
        guard message.name == "museDownload",
              let body = message.body as? [String: Any],
              let filename = body["filename"] as? String,
              let dataUrl = body["dataUrl"] as? String,
              let comma = dataUrl.firstIndex(of: ","),
              let data = Data(base64Encoded: String(dataUrl[dataUrl.index(after: comma)...])) else {
            onDownload?("下载失败：拿不到文件内容")
            return
        }
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dest = WebViewPool.uniqueURL(in: dir, filename: filename)
        do {
            try data.write(to: dest)
            onDownload?("下载完成，已保存到「文件」App")
        } catch {
            onDownload?("下载失败：\(error.localizedDescription)")
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        state?.isLoading = true
        clearLoadError()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        state?.isLoading = false
        state?.canGoBack = webView.canGoBack
        state?.canGoForward = webView.canGoForward
        let url = webView.url?.absoluteString ?? ""
        state?.currentURLString = url
        if !url.isEmpty { onURLChange?(accountID, url) }
        clearLoadError()
        // The task probe is a page script: (re)start it on every full
        // navigation, so a fresh page is observed from the start. The
        // script is idempotent, and the SPA keeps it alive across
        // in-page navigation.
        if taskProbeEnabled {
            webView.evaluateJavaScript(TaskProbe.buildStartScript(), completionHandler: nil)
        }
    }

    /// 记录主框导航，供失败时区分主框 / 子框。子框（iframe、广告）失败
    /// 不报，避免页面明明能看却弹错。
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        if navigationAction.targetFrame?.isMainFrame == true {
            pendingMainFrameURL = navigationAction.request.url
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        state?.isLoading = false
        // 已提交的导航中途失败：只有从没加载出过内容（白屏）才报，
        // 已有页面时不打扰。
        guard (error as NSError).code != NSURLErrorCancelled,
              webView.url == nil else { return }
        reportLoadError(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        state?.isLoading = false
        // -999 是取消（重定向 / 换账号时常见），不是失败。
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        // 只报主框失败。拿不到待验 URL 时，只有从没加载出过内容才报。
        // 注：NSURLErrorFailingURLKey 这个常量在 Xcode 27 / Swift 6 里
        // 不进 Swift 作用域，直接用它的字符串值当 key（等价）。
        let failingURL = (error as NSError).userInfo["NSURLErrorFailingURLKey"] as? URL
        let isMainFrame: Bool
        if let pending = pendingMainFrameURL, let failing = failingURL {
            isMainFrame = pending == failing
        } else {
            isMainFrame = webView.url == nil
        }
        guard isMainFrame else { return }
        reportLoadError(error)
    }

    /// 主框加载失败：记到共享 state 上，BrowserView 弹错误卡片，
    /// 不再静默白屏。
    private func reportLoadError(_ error: Error) {
        state?.loadError = "页面加载失败：\(error.localizedDescription)"
        state?.loadErrorAccountID = accountID
    }

    private func clearLoadError() {
        guard state?.loadErrorAccountID == accountID else { return }
        state?.loadError = nil
        state?.loadErrorAccountID = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        if let http = navigationResponse.response as? HTTPURLResponse,
           let disposition = http.value(forHTTPHeaderField: "Content-Disposition")?.lowercased(),
           disposition.hasPrefix("attachment"),
           navigationResponse.isForMainFrame {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView,
                 navigationResponse: WKNavigationResponse,
                 didBecome download: WKDownload) {
        download.delegate = self
        onDownload?("开始下载")
    }

    func download(_ download: WKDownload,
                  decideDestinationUsing response: URLResponse,
                  suggestedFilename: String,
                  completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        // Same name twice used to fail the download: WKDownload will not
        // overwrite an existing file. Give it a free name instead.
        completionHandler(WebViewPool.uniqueURL(in: dir, filename: suggestedFilename))
    }

    func downloadDidFinish(_ download: WKDownload) {
        onDownload?("下载完成，已保存到「文件」App")
    }

    func download(_ download: WKDownload,
                  didFailWithError error: Error,
                  resumeData: Data?) {
        onDownload?("下载失败：\(error.localizedDescription)")
    }

    // Camera / microphone: grant only for muse.ai origins.
    func webView(_ webView: WKWebView,
                 requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        if origin.host == "muse.ai" || origin.host.hasSuffix(".muse.ai") {
            decisionHandler(.grant)
        } else {
            decisionHandler(.deny)
        }
    }
}

@MainActor
final class WebViewPool: ObservableObject {
    let state = WebViewState()
    private var webViews: [UUID: WKWebView] = [:]
    private var coordinators: [UUID: PoolCoordinator] = [:]

    // MARK: - VPN 感知（只用于报错提示，不改路由）

    /// 当前是否有 VPN（Shadowrocket 这类）在工作。NWPathMonitor 监听：
    /// VPN 隧道在 iOS 上表现为 utun 接口（类型 .other）。只用来在加载
    /// 失败时提示可能是 VPN 与代理冲突，不做自动绕过——VPN 开着时账号
    /// 仍要走自己的代理，否则 3 个号就全挤到 VPN 的一个节点上了。
    @Published var isVPNActive = false
    /// 手动点过「不用代理打开」的账号（本会话内有效，改代理后清除）。
    private var proxyBypassedAccounts: Set<UUID> = []
    private var pathMonitor: NWPathMonitor?

    init() {
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let active = path.availableInterfaces.contains {
                $0.type == .other || $0.name.hasPrefix("utun")
            }
            Task { @MainActor [weak self] in
                guard let self, active != self.isVPNActive else { return }
                self.isVPNActive = active
            }
        }
        monitor.start(queue: DispatchQueue(label: "MuseLauncher.vpn-monitor"))
    }

    /// 错误卡片里的「重试」：清掉错误，重载当前 WebView。
    func reload(for accountID: UUID) {
        clearLoadError(for: accountID)
        webViews[accountID]?.reload()
    }

    /// 错误卡片里的「不用代理打开」：本会话内该账号跳过代理，
    /// 重建 WebView 直连（走系统网络，也就是走 Shadowrocket 的节点）。
    func bypassProxy(for accountID: UUID) {
        proxyBypassedAccounts.insert(accountID)
        clearLoadError(for: accountID)
        remove(for: accountID)
    }

    /// 换代理后手动绕过失效：新代理值得再试一次。
    func clearProxyBypass(for accountID: UUID) {
        proxyBypassedAccounts.remove(accountID)
    }

    func clearLoadError(for accountID: UUID) {
        if state.loadErrorAccountID == accountID {
            state.loadError = nil
            state.loadErrorAccountID = nil
        }
    }

    // MARK: - Auto-approve (L1/L2)

    /// 0 = off, 1 = current account only, 2 = all accounts (foreground).
    private var autoApproveLevel = 0
    private var currentAccountID: UUID?
    private var approveTimer: Timer?
    /// Native kick timer for the task probe (see setTaskProbe).
    private var taskProbeTimer: Timer?

    /// Called from BrowserView when the level or the current account
    /// changes. Starts a 1.5s poll while enabled, stops it when off.
    func setAutoApprove(level: Int, currentAccountID: UUID?) {
        autoApproveLevel = level
        self.currentAccountID = currentAccountID
        approveTimer?.invalidate()
        approveTimer = nil
        guard level > 0 else { return }
        approveTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.runAutoApprove() }
        }
    }

    // MARK: - Task probe (notifications / completion sound)

    /// Task-probe events from any pooled web view (started / progress /
    /// review / completed). Forwarded by each coordinator; the app sets
    /// it to forward into the TaskNotificationCenter.
    var onTaskEvent: ((UUID, TaskProbe.ParsedTaskEvent) -> Void)?

    /// Whether the probe is running. Mirrors the notification / sound
    /// switches: on when either is enabled.
    private var taskProbeEnabled = false

    /// Pending Continue handoff: context exported from the account the
    /// user switched away from, waiting for the target account's page to
    /// load so it can be pre-filled into the composer. Set by the old
    /// BrowserView before switching; consumed (and cleared) by the
    /// target's BrowserView on appear. The old view is replaced by the
    /// switch, so the handoff state has to live here, not in a view.
    var pendingHandoff: (accountID: UUID, context: String)?
    /// A one-line notice for the target account's view (e.g. the export
    /// found no context to carry). Same lifecycle as pendingHandoff.
    var pendingNotice: (accountID: UUID, message: String)?

    /// Turn the task probe on or off for all pooled web views (mirrors
    /// setAutoApprove). The per-page script is (re)started on the next
    /// navigation completion. Enabling it on an already-loaded view also
    /// injects it immediately, so the current page is observed.
    func setTaskProbe(enabled: Bool) {
        taskProbeEnabled = enabled
        for (id, coordinator) in coordinators {
            coordinator.taskProbeEnabled = enabled
            if enabled, let webView = webViews[id] {
                webView.evaluateJavaScript(TaskProbe.buildStartScript(), completionHandler: nil)
            }
        }
        // Native kick: the probe lives in the page, and a pooled web view
        // that is not on screen gets its own timers (setInterval /
        // setTimeout) throttled by WebKit — a short reply in another
        // account can arrive and finish before the page ever re-checks,
        // and a static page then triggers nothing at all. Kick every
        // pooled web view on a timer instead, the same way L2
        // auto-approve polls hidden views: evaluateJavaScript still
        // runs there. The probe's checkNow is a no-op when idle and
        // nothing changed, so the kick is cheap.
        taskProbeTimer?.invalidate()
        taskProbeTimer = nil
        guard enabled else { return }
        taskProbeTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.runTaskProbeKick() }
        }
    }

    /// Kick the task probe in every pooled web view (visible or not):
    /// each probe re-checks its idle state / active task right now
    /// instead of waiting for its own (possibly throttled) in-page
    /// timers. Events still arrive through the normal museTask channel.
    private func runTaskProbeKick() {
        guard taskProbeEnabled else { return }
        for view in webViews.values {
            view.evaluateJavaScript(TaskProbe.checkNowScript, completionHandler: nil)
        }
    }

    /// Whether the given account currently opens without its proxy
    /// (session-only "不用代理打开" from the error card). The quota probe
    /// mirrors it: a quota read must not route through a proxy the user
    /// just bypassed.
    func isProxyBypassed(for accountID: UUID) -> Bool {
        proxyBypassedAccounts.contains(accountID)
    }

    /// The pooled web view for an account, if one has been created. Used
    /// by Continue: the source account's page is only read when it has
    /// already been opened at least once.
    func webViewIfExists(for accountID: UUID) -> WKWebView? {
        webViews[accountID]
    }

    /// Export the current account's recent conversation (Continue
    /// handoff). Runs the export JS, then builds the compact handoff text
    /// (last 8 messages, capped). Returns nil when the page is not a chat
    /// or the export found nothing.
    func exportConversation(from accountID: UUID) async -> String? {
        guard let webView = webViews[accountID] else { return nil }
        guard let raw = try? await webView.evaluateJavaScript(TaskProbe.exportConversationJs) as? String,
              !raw.isEmpty else { return nil }
        return TaskProbe.handoffText(fromExportJSON: raw)
    }

    /// Inject a pre-filled message into an account's composer (Continue
    /// handoff). Returns true when the page reported the composer was set.
    func injectComposer(text: String, into accountID: UUID) async -> Bool {
        guard let webView = webViews[accountID] else { return false }
        let script = TaskProbe.buildInjectComposerJs(text: text)
        let result = try? await webView.evaluateJavaScript(script)
        return TaskProbe.parseInjectResult(result)
    }

    private func runAutoApprove() {
        guard autoApproveLevel > 0 else { return }
        let targets: [WKWebView]
        if autoApproveLevel >= 2 {
            // L2: every pooled web view, visible or hidden. The app is in
            // the foreground so hidden views are alive; WebKit may throttle
            // their timers, but evaluateJavaScript still runs.
            targets = Array(webViews.values)
        } else if let id = currentAccountID, let view = webViews[id] {
            targets = [view]
        } else {
            return
        }
        for view in targets {
            view.evaluateJavaScript(Self.approveScript, completionHandler: nil)
        }
    }

    /// Click the approve button if one is showing. Priority order:
    /// 始终允许 > 允许 > 审核 (clicking 审核 opens the review panel, and
    /// the next poll then finds 允许 inside it). Exact text match only,
    /// visible and enabled buttons only; 拒绝 / 取消 family is never
    /// touched, and neither is anything about history records.
    static let approveScript = """
    (function(){
      var order = ['\\u59cb\\u7ec8\\u5141\\u8bb8','Always allow','\\u5141\\u8bb8','Allow','\\u5ba1\\u6838','Review'];
      var btns = Array.from(document.querySelectorAll('button'));
      for (var i = 0; i < order.length; i++) {
        var b = btns.find(function(x){
          return x.innerText && x.innerText.trim() === order[i] && !x.disabled && x.offsetParent !== null;
        });
        if (b) { b.click(); return order[i]; }
      }
      return '';
    })()
    """

    // MARK: - Blob-download bridge

    /// WKWebView cannot download blob: links at all: an <a download>
    /// pointing at a blob URL never reaches the download delegate, so the
    /// page reports "下载失败，请重试". Intercept those clicks in the page,
    /// read the blob as a data URL and hand it to native code, which saves
    /// it to Documents. Plain http(s) download links are left alone: they
    /// still go through the attachment-download path above.
    static let downloadBridgeScript = """
    document.addEventListener('click', function(e){
      var a = e.target && e.target.closest ? e.target.closest('a[href^="blob:"]') : null;
      if (!a) return;
      e.preventDefault();
      e.stopPropagation();
      var name = a.getAttribute('download') || 'download';
      fetch(a.href).then(function(r){ return r.blob(); }).then(function(blob){
        var reader = new FileReader();
        reader.onloadend = function(){
          window.webkit.messageHandlers.museDownload.postMessage({filename: name, dataUrl: reader.result});
        };
        reader.readAsDataURL(blob);
      }).catch(function(err){
        window.webkit.messageHandlers.museDownload.postMessage({filename: name, dataUrl: ''});
      });
    }, true);
    """

    /// A free file name in dir: "a.png", "a (1).png", "a (2).png", …
    static func uniqueURL(in dir: URL, filename: String) -> URL {
        let clean = filename.isEmpty ? "download" : filename
        var dest = dir.appendingPathComponent(clean)
        guard FileManager.default.fileExists(atPath: dest.path) else { return dest }
        let ext = (clean as NSString).pathExtension
        let base = (clean as NSString).deletingPathExtension
        var i = 1
        repeat {
            let name = ext.isEmpty ? "\(base) (\(i))" : "\(base) (\(i)).\(ext)"
            dest = dir.appendingPathComponent(name)
            i += 1
        } while FileManager.default.fileExists(atPath: dest.path)
        return dest
    }

    /// Get-or-create the web view for this account. Created once, loaded
    /// once (last page, or https://muse.ai/ for a new account), then kept.
    func webView(for account: Account,
                 onURLChange: @escaping (UUID, String) -> Void,
                 onDownload: @escaping (String) -> Void) -> WKWebView {
        if let existing = webViews[account.id] {
            coordinators[account.id]?.onURLChange = onURLChange
            coordinators[account.id]?.onDownload = onDownload
            coordinators[account.id]?.onTaskEvent = onTaskEvent
            return existing
        }
        let store = WKWebsiteDataStore(forIdentifier: account.storeID)
        // Per-account proxy, iOS 17+: set on the data store BEFORE the
        // web view is created. WebKit only applies it to content processes
        // created after the write, so changing a proxy recreates the view
        // (see remove(for:)), it never hot-swaps mid-page.
        // 代理是否生效：手动「不用代理打开」优先跳过。VPN 开着也不自动
        // 跳过——VPN 开着时账号仍要走自己的代理，否则 3 个号就全挤到
        // VPN 的一个节点上了。VPN 与代理的冲突靠 Shadowrocket 里把
        // 代理域名设为直连来解（见错误卡片提示）。
        let proxyBypassed = proxyBypassedAccounts.contains(account.id)
        if !proxyBypassed, let proxy = account.proxy, proxy.isValid,
           let config = WebViewPool.proxyConfiguration(for: proxy, accountID: account.id) {
            store.proxyConfigurations = [config]
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []

        let coordinator = PoolCoordinator(accountID: account.id, state: state)
        // A web view created while the probe is already on must get it on
        // its first load too (e.g. recreated after a proxy change, when
        // no BrowserView.onAppear fires to re-run setTaskProbe).
        coordinator.taskProbeEnabled = taskProbeEnabled
        coordinator.onURLChange = onURLChange
        coordinator.onDownload = onDownload
        coordinator.onTaskEvent = onTaskEvent
        // Blob-download bridge + auto-approve polling need the coordinator
        // as the page's message handler / script host. Added before the
        // web view is created, so it is live from the first page load.
        let contentController = WKUserContentController()
        contentController.add(coordinator, name: "museDownload")
        contentController.add(coordinator, name: "museTask")
        contentController.addUserScript(WKUserScript(
            source: Self.downloadBridgeScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        configuration.userContentController = contentController
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.customUserAgent = WebViewContainer.mobileUserAgent
        coordinator.webView = webView
        webViews[account.id] = webView
        coordinators[account.id] = coordinator

        let startURL: URL
        if let last = account.lastURL, let url = URL(string: last), url.scheme != nil {
            startURL = url
        } else {
            startURL = URL(string: "https://muse.ai/")!
        }
        webView.load(URLRequest(url: startURL))
        return webView
    }

    /// Drop the cached view for an account. The next switch recreates it
    /// (with the account's current proxy). Used when the proxy changes
    /// and when the account is deleted.
    func remove(for accountID: UUID) {
        webViews[accountID]?.stopLoading()
        webViews.removeValue(forKey: accountID)
        coordinators.removeValue(forKey: accountID)
    }

    /// Build a Network-framework proxy config from an account's proxy.
    /// Same type is used for the URLSession health check, so a passing
    /// test means the web view will route the same way.
    static func proxyConfiguration(for proxy: ProxyConfig, accountID: UUID) -> ProxyConfiguration? {
        guard let port = NWEndpoint.Port(rawValue: UInt16(proxy.port)) else { return nil }
        let endpoint = NWEndpoint.hostPort(host: .name(proxy.host, nil), port: port)
        let config: ProxyConfiguration
        switch proxy.scheme {
        case .http:
            config = ProxyConfiguration(httpCONNECTProxy: endpoint)
        case .https:
            // WebKit has no httpsProxy: label. An HTTP CONNECT proxy
            // tunnels HTTPS traffic too, so https uses the same
            // httpCONNECTProxy initializer as http.
            config = ProxyConfiguration(httpCONNECTProxy: endpoint)
        case .socks5:
            // WebKit spells it socksv5Proxy, not socks5Proxy.
            config = ProxyConfiguration(socksv5Proxy: endpoint)
        }
        if let username = proxy.username, !username.isEmpty,
           let password = KeychainHelper.getProxyPassword(accountID: accountID) {
            config.applyCredential(username: username, password: password)
        }
        return config
    }

    /// Answers the proxy 407 challenge with the typed username/password.
    /// iOS has no username/password keys for connectionProxyDictionary,
    /// so credentials go through the delegate instead of the dictionary.
    private final class ProxyAuthDelegate: NSObject, URLSessionDelegate {
        let username: String
        let password: String
        init(username: String, password: String) {
            self.username = username
            self.password = password
        }
        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            // NOTE: NSURLAuthenticationMethodHTTPProxy 常量在这个 SDK 的 Swift 里不可见，
            // 直接用它的字符串值比较（authenticationMethod 本身就是 String）。
            if challenge.protectionSpace.authenticationMethod == "NSURLAuthenticationMethodHTTPProxy" {
                completionHandler(.useCredential, URLCredential(user: username, password: password, persistence: .forSession))
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
        }
    }

    /// 检测失败时给界面看的原因：HTTP 状态和空响应都单独说明，
    /// 不让 JSONDecoder 的“数据丢失 (4865)”背锅。
    private enum ProxyTestError: LocalizedError {
        case httpStatus(String, Int)
        case emptyResponse(String)
        var errorDescription: String? {
            switch self {
            case .httpStatus(let url, let code):
                return "代理已通，但 \(url) 返回 HTTP \(code)（目标站不可达或被限）"
            case .emptyResponse(let url):
                return "代理已通，但 \(url) 返回了空数据"
            }
        }
    }

    /// Health check: fetch ipinfo.io/json through the given proxy and
    /// return "IP · 国家" on success. Only save a proxy after this passes.
    /// NOTE (2026-12-09): 之前用 URLSession + ProxyConfiguration（Network 框架）
    /// 测域名代理时，域名能解析、代理本身通（外面测 407 可达），检测却直接报
    /// "错误的 URL"（-1000），HTTP/HTTPS 都一样。改走经典的
    /// connectionProxyDictionary。iOS 上只有 HTTP 三个键可用：
    /// kCFNetworkProxiesHTTPS*、kCFNetworkProxiesSOCKS* 在 iOS 上不可用，
    /// 用户名/密码常量在 iOS 上也不存在——HTTP 代理用 CONNECT 隧道 HTTPS，
    /// 所以只填 HTTP 一组就够；账号密码走 URLSessionDelegate 回 407 挑战。
    /// SOCKS 仍走原来的 ProxyConfiguration（Network 框架支持 socksv5）。
    /// 网页本身走的 WKWebsiteDataStore.proxyConfigurations 不动，那是 WebKit 的原生路子。
    static func testProxy(_ proxy: ProxyConfig, accountID: UUID, password: String?) async -> Result<String, Error> {
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = 10
        let username = proxy.username.flatMap { $0.isEmpty ? nil : $0 }
        let pwd = password.flatMap { $0.isEmpty ? nil : $0 }
        switch proxy.scheme {
        case .http, .https:
            sessionConfig.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable: true,
                kCFNetworkProxiesHTTPProxy: proxy.host,
                kCFNetworkProxiesHTTPPort: proxy.port,
            ]
        case .socks5:
            if let config = proxyConfiguration(for: proxy, accountID: accountID) {
                if let username, let pwd {
                    config.applyCredential(username: username, password: pwd)
                }
                sessionConfig.proxyConfigurations = [config]
            }
        }
        var delegate: ProxyAuthDelegate?
        if let username, let pwd {
            delegate = ProxyAuthDelegate(username: username, password: pwd)
        }
        let session = URLSession(configuration: sessionConfig, delegate: delegate, delegateQueue: nil)
        // 先试 ipinfo.io（带国家/城市），不行再试 ipify（只返回 IP）。
        // 之前不查 HTTP 状态：目标站返回错误状态 + 空 body 时，JSONDecoder 对空
        // 数据报“数据丢失 (4865)”，看起来像代理坏了，其实是目标站的问题。
        // 只要拿到 HTTP 响应就说明代理隧道是通的；两个目标都失败才算检测失败。
        struct Info: Decodable { var ip: String; var country: String?; var city: String? }
        var lastError: Error?
        for urlString in ["https://ipinfo.io/json", "https://api.ipify.org?format=json"] {
            do {
                let (data, response) = try await session.data(from: URL(string: urlString)!)
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                guard status == 200 else {
                    lastError = ProxyTestError.httpStatus(urlString, status)
                    continue
                }
                guard !data.isEmpty else {
                    lastError = ProxyTestError.emptyResponse(urlString)
                    continue
                }
                let info = try JSONDecoder().decode(Info.self, from: data)
                let place = [info.country, info.city].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                return .success(place.isEmpty ? info.ip : "\(info.ip) · \(place)")
            } catch {
                lastError = error
                continue
            }
        }
        return .failure(lastError ?? ProxyTestError.emptyResponse("https://ipinfo.io/json"))
    }
}

/// Shows the pooled web view for the current account inside a container.
/// No .id() recreation, no reload on switch: the container just swaps
/// which pooled view is its child.
struct PooledWebView: UIViewRepresentable {
    @ObservedObject var pool: WebViewPool
    let account: Account
    var onURLChange: (UUID, String) -> Void
    var onDownload: (String) -> Void

    func makeUIView(context: Context) -> UIView {
        UIView()
    }

    func updateUIView(_ container: UIView, context: Context) {
        let webView = pool.webView(for: account, onURLChange: onURLChange, onDownload: onDownload)
        if container.subviews.first !== webView {
            container.subviews.forEach { $0.removeFromSuperview() }
            webView.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(webView)
            NSLayoutConstraint.activate([
                webView.topAnchor.constraint(equalTo: container.topAnchor),
                webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            ])
        }
    }
}
