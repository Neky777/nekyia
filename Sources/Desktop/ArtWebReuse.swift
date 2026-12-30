import AppKit
import WebKit

/// Keep at most one empty view briefly after closing a board. Never hand
/// WebKit to a new panel until the old document and its frames have gone.
@MainActor
final class ArtWebReuse: NSObject, WKNavigationDelegate {
    private var spare: WKWebView?
    private var project: UUID?
    private var blank: WKNavigation?
    private var expiry: Task<Void, Never>?

    func take(for id: UUID) -> WKWebView {
        defer { clear() }
        if let spare, project == id, blank == nil, !spare.isLoading {
            return spare
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.userContentController = WKUserContentController()
        return WKWebView(frame: .zero, configuration: config)
    }

    func park(_ view: WKWebView, for id: UUID) {
        clear()
        // Bound WebKit's navigation list as well as the inactivity window.
        guard view.backForwardList.backList.count < 12 else {return}
        spare = view
        project = id
        view.navigationDelegate = self
        blank = view.loadHTMLString("<!doctype html><body style='background:black'>", baseURL: nil)
        guard blank != nil else {clear(); return}
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            self?.clear()
        }
    }

    func clear() {
        expiry?.cancel()
        expiry = nil
        spare?.navigationDelegate = nil
        spare = nil
        project = nil
        blank = nil
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === spare, let blank, navigation === blank {self.blank = nil}
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === spare { clear() }
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let allowed = webView === spare && action.targetFrame?.isMainFrame == true &&
                      action.request.url?.absoluteString == "about:blank"
        decisionHandler(allowed ? .allow : .cancel)
    }
}
