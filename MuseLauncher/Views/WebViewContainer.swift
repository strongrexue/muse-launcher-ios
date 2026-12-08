import SwiftUI
import WebKit

/// A single WKWebView bound to one persistent WKWebsiteDataStore (one account).
/// Recreating this view with a different `storeID` gives full profile isolation.
struct WebViewContainer: UIViewRepresentable {
    let storeID: UUID
    let startURL: URL
    @Binding var isLoading: Bool
    @Binding var canGoBack: Bool
    @Binding var canGoForward: Bool
    @Binding var currentURLString: String
    @Binding var navigateRequest: WebNavigationRequest?
    @Binding var refreshToken: Int
    @Binding var goBackToken: Int
    @Binding var goForwardToken: Int
    var onDownload: ((String) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: storeID)
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.customUserAgent = Self.desktopUserAgent

        context.coordinator.webView = webView
        webView.load(URLRequest(url: startURL))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if let request = navigateRequest {
            DispatchQueue.main.async { self.navigateRequest = nil }
            if let url = URL(string: request.urlString), url.scheme != nil {
                webView.load(URLRequest(url: url))
            } else {
                let encoded = request.urlString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? request.urlString
                let search = "https://www.google.com/search?q=\(encoded)"
                if let url = URL(string: search) { webView.load(URLRequest(url: url)) }
            }
        }
        if refreshToken != context.coordinator.lastRefreshToken {
            context.coordinator.lastRefreshToken = refreshToken
            webView.reload()
        }
        if goBackToken != context.coordinator.lastBackToken {
            context.coordinator.lastBackToken = goBackToken
            webView.goBack()
        }
        if goForwardToken != context.coordinator.lastForwardToken {
            context.coordinator.lastForwardToken = goForwardToken
            webView.goForward()
        }
    }

    static func removeStore(for storeID: UUID, completion: (@Sendable (Error?) -> Void)? = nil) {
        WKWebsiteDataStore.remove(forIdentifier: storeID, completionHandler: completion ?? { _ in })
    }

    private static let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
        var parent: WebViewContainer
        weak var webView: WKWebView?
        var lastRefreshToken = 0
        var lastBackToken = 0
        var lastForwardToken = 0

        init(_ parent: WebViewContainer) {
            self.parent = parent
            self.lastRefreshToken = parent.refreshToken
            self.lastBackToken = parent.goBackToken
            self.lastForwardToken = parent.goForwardToken
        }

        // MARK: - WKNavigationDelegate

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.isLoading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.isLoading = false
            parent.canGoBack = webView.canGoBack
            parent.canGoForward = webView.canGoForward
            parent.currentURLString = webView.url?.absoluteString ?? ""
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.isLoading = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.isLoading = false
        }

        private func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
            if let http = navigationResponse.response as? HTTPURLResponse,
               let disposition = http.value(forHTTPHeaderField: "Content-Disposition")?.lowercased(),
               disposition.hasPrefix("attachment"),
               navigationResponse.isForMainFrame {
                decisionHandler(.download)
                return
            }
            decisionHandler(.allow)
        }

        // MARK: - Download handoff (WKNavigationDelegate)

        func webView(_ webView: WKWebView,
                     navigationResponse: WKNavigationResponse,
                     didBecome download: WKDownload) {
            download.delegate = self
            parent.onDownload?("开始下载")
        }

        // MARK: - WKDownloadDelegate

        func download(_ download: WKDownload,
                      decideDestinationUsing response: URLResponse,
                      suggestedFilename: String,
                      completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
            let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            completionHandler(dir.appendingPathComponent(suggestedFilename))
        }

        func downloadDidFinish(_ download: WKDownload) {
            parent.onDownload?("下载完成，已保存到「文件」App")
        }

        func download(_ download: WKDownload,
                      didFailWithError error: Error,
                      resumeData: Data?) {
            parent.onDownload?("下载失败：\(error.localizedDescription)")
        }
    }
}

struct WebNavigationRequest: Equatable {
    let urlString: String
}
