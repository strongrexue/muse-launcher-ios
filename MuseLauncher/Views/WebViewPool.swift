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
}

final class PoolCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    let accountID: UUID
    weak var state: WebViewState?
    var onURLChange: ((UUID, String) -> Void)?
    var onDownload: ((String) -> Void)?
    weak var webView: WKWebView?

    init(accountID: UUID, state: WebViewState) {
        self.accountID = accountID
        self.state = state
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        state?.isLoading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        state?.isLoading = false
        state?.canGoBack = webView.canGoBack
        state?.canGoForward = webView.canGoForward
        let url = webView.url?.absoluteString ?? ""
        state?.currentURLString = url
        if !url.isEmpty { onURLChange?(accountID, url) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        state?.isLoading = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        state?.isLoading = false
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
        completionHandler(dir.appendingPathComponent(suggestedFilename))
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

    /// Get-or-create the web view for this account. Created once, loaded
    /// once (last page, or https://muse.ai/ for a new account), then kept.
    func webView(for account: Account,
                 onURLChange: @escaping (UUID, String) -> Void,
                 onDownload: @escaping (String) -> Void) -> WKWebView {
        if let existing = webViews[account.id] {
            coordinators[account.id]?.onURLChange = onURLChange
            coordinators[account.id]?.onDownload = onDownload
            return existing
        }
        let store = WKWebsiteDataStore(forIdentifier: account.storeID)
        // Per-account proxy, iOS 17+: set on the data store BEFORE the
        // web view is created. WebKit only applies it to content processes
        // created after the write, so changing a proxy recreates the view
        // (see remove(for:)), it never hot-swaps mid-page.
        if let proxy = account.proxy, proxy.isValid,
           let config = WebViewPool.proxyConfiguration(for: proxy, accountID: account.id) {
            store.proxyConfigurations = [config]
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []

        let coordinator = PoolCoordinator(accountID: account.id, state: state)
        coordinator.onURLChange = onURLChange
        coordinator.onDownload = onDownload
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

    /// Insert dictation text into the Muse composer of the given account.
    /// Tries a <textarea> first (React-safe native value setter + input
    /// event), then a contenteditable composer. Calls back with whether
    /// anything was inserted; the caller falls back to the clipboard.
    func insertText(_ text: String, for accountID: UUID, completion: @escaping (Bool) -> Void) {
        guard let webView = webViews[accountID] else { completion(false); return }
        guard let jsonText = try? JSONSerialization.data(withJSONObject: [text], options: []),
              var json = String(data: jsonText, encoding: .utf8) else {
            completion(false)
            return
        }
        // json is ["..."]; strip the array brackets to get a quoted string.
        json.removeFirst()
        json.removeLast()
        let script = """
        (function(){
          var t = \(json);
          var ta = document.querySelector('textarea');
          if (ta) {
            ta.focus();
            var setter = Object.getOwnPropertyDescriptor(window.HTMLTextAreaElement.prototype, 'value').set;
            setter.call(ta, (ta.value ? ta.value + ' ' : '') + t);
            ta.dispatchEvent(new Event('input', {bubbles: true}));
            return true;
          }
          var ce = document.querySelector('[contenteditable="true"]');
          if (ce) {
            ce.focus();
            document.execCommand('insertText', false, t);
            ce.dispatchEvent(new Event('input', {bubbles: true}));
            return true;
          }
          return false;
        })()
        """
        webView.evaluateJavaScript(script) { result, _ in
            completion((result as? Bool) ?? false)
        }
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

    /// Health check: fetch ipinfo.io/json through the given proxy and
    /// return "IP · 国家" on success. Only save a proxy after this passes.
    static func testProxy(_ proxy: ProxyConfig, accountID: UUID, password: String?) async -> Result<String, Error> {
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = 10
        if let config = proxyConfiguration(for: proxy, accountID: accountID) {
            // If the password was just typed (not yet saved), use it directly.
            if let username = proxy.username, !username.isEmpty, let password,
               !password.isEmpty {
                config.applyCredential(username: username, password: password)
            }
            sessionConfig.proxyConfigurations = [config]
        }
        let session = URLSession(configuration: sessionConfig)
        do {
            let (data, _) = try await session.data(from: URL(string: "https://ipinfo.io/json")!)
            struct Info: Decodable { var ip: String; var country: String?; var city: String? }
            let info = try JSONDecoder().decode(Info.self, from: data)
            return .success("\(info.ip) · \(info.country ?? "") \(info.city ?? "")")
        } catch {
            return .failure(error)
        }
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
