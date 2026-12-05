import Foundation
import WebKit
#if canImport(UIKit)
import UIKit
#endif

enum WebViewFetchError: LocalizedError {
    case timeout

    var errorDescription: String? {
        "The page did not produce the video data in time. Check the connection and try again."
    }
}

/// Loads a page in an off-screen WKWebView so the site's own JavaScript can run (anti-bot
/// challenges, signed API requests), then returns the first piece of text accepted by `accept`:
/// either the value of `pageExpression` evaluated after each load, or the body of a fetch/XHR
/// response whose URL contains `responsePattern`.
@MainActor
final class WebViewFetcher: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    static let messageName = "videoDownCapture"

    private let webView: WKWebView
    private let pageExpression: String
    private let accept: (String) -> Bool
    private var continuation: CheckedContinuation<String, Error>?
    private var pollTimer: Timer?
    private var timeoutTask: Task<Void, Never>?
    private var lastDiagnostics = ""

    #if DEBUG
    /// Opt-in tracing for debugging site changes: launch with `-VideoDownWebViewLog YES`.
    private let tracing = UserDefaults.standard.bool(forKey: "VideoDownWebViewLog")
    #else
    private let tracing = false
    #endif

    private func trace(_ message: @autoclosure () -> String) {
        if tracing { print("[WebViewFetcher] \(message())") }
    }

    private init(userAgent: String?, responsePattern: String, pageExpression: String, accept: @escaping (String) -> Bool) {
        let configuration = WKWebViewConfiguration()
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: Self.interceptorScript(pattern: responsePattern), injectionTime: .atDocumentStart, forMainFrameOnly: false))
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "VideoDownWebViewLog") {
            // Reports the URL of every API request the page makes, to see which endpoint carries the data.
            let requestLogger = """
            (function () {
                var post = function (u) { try { window.webkit.messageHandlers.\(Self.messageName).postMessage('URL:' + String(u).slice(0, 200)); } catch (e) {} };
                var f = window.fetch;
                window.fetch = function (input) { post((typeof input === 'string') ? input : (input && input.url)); return f.apply(this, arguments); };
                var o = XMLHttpRequest.prototype.open;
                XMLHttpRequest.prototype.open = function (m, u) { post(u); return o.apply(this, arguments); };
            })();
            """
            controller.addUserScript(WKUserScript(source: requestLogger, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        #endif
        configuration.userContentController = controller
        configuration.websiteDataStore = .default()
        // The page is never shown: keep its media from playing, going fullscreen or into picture in picture.
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsPictureInPictureMediaPlayback = false
        configuration.allowsAirPlayForMediaPlayback = false
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: configuration)
        if let userAgent {
            webView.customUserAgent = userAgent
        }
        self.pageExpression = pageExpression
        self.accept = accept
        super.init()
        controller.add(self, name: Self.messageName)
        webView.navigationDelegate = self
    }

    static func fetch(
        _ url: URL,
        userAgent: String? = nil,
        responsePattern: String,
        pageExpression: String,
        timeout: TimeInterval = 30,
        accept: @escaping (String) -> Bool
    ) async throws -> String {
        let fetcher = WebViewFetcher(userAgent: userAgent, responsePattern: responsePattern, pageExpression: pageExpression, accept: accept)
        return try await fetcher.run(url, timeout: timeout)
    }

    private func run(_ url: URL, timeout: TimeInterval) async throws -> String {
        attachOffscreen()
        defer { cleanup() }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self?.finish(.failure(WebViewFetchError.timeout))
            }
            trace("load \(url.absoluteString) ua=\(webView.customUserAgent ?? "default")")
            webView.load(URLRequest(url: url))
        }
    }

    private func finish(_ result: Result<String, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
    }

    /// WebKit pauses JavaScript in web views that are not in a window, so park it invisibly in the app's window.
    private func attachOffscreen() {
        #if canImport(UIKit)
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first else { return }
        webView.frame = CGRect(x: 0, y: 0, width: window.bounds.width, height: window.bounds.height)
        webView.alpha = 0
        webView.isUserInteractionEnabled = false
        window.insertSubview(webView, at: 0)
        #endif
    }

    private func cleanup() {
        pollTimer?.invalidate()
        pollTimer = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        webView.pauseAllMediaPlayback()
        webView.closeAllMediaPresentations()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.configuration.userContentController.removeAllUserScripts()
        #if canImport(UIKit)
        webView.removeFromSuperview()
        #endif
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        trace("navigate main=\(navigationAction.targetFrame?.isMainFrame ?? false) \(navigationAction.request.url?.absoluteString.prefix(160) ?? "-")")
        // Pages sometimes try to open their native app through a custom URL scheme; never leave the web.
        let scheme = navigationAction.request.url?.scheme?.lowercased() ?? ""
        decisionHandler(["http", "https", "about", "blob", "data"].contains(scheme) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        trace("commit \(webView.url?.absoluteString.prefix(160) ?? "-")")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        trace("fail \(error)")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        trace("web content process terminated")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        trace("finish \(webView.url?.absoluteString.prefix(160) ?? "-") title=\(webView.title ?? "-")")
        startPolling()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        trace("fail provisional \(error)")
        // Pages that solve a challenge reload themselves, which cancels the pending navigation; that is not a failure.
        if (error as NSError).code != NSURLErrorCancelled {
            finish(.failure(error))
        }
    }

    private func startPolling() {
        pollTimer?.invalidate()
        evaluatePage()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.evaluatePage() }
        }
    }

    private func evaluatePage() {
        guard continuation != nil else { return }
        if tracing {
            let probe = "JSON.stringify({u: location.href, t: document.title, r: !!window._ROUTER_DATA, v: document.visibilityState, x: (document.body && document.body.innerText || '').replace(/\\s+/g, ' ').slice(0, 100)})"
            webView.evaluateJavaScript(probe) { [weak self] result, error in
                guard let self else { return }
                let summary = (result as? String) ?? "error: \(String(describing: error))"
                if summary != self.lastDiagnostics {
                    self.lastDiagnostics = summary
                    self.trace("page \(summary)")
                }
            }
        }
        webView.evaluateJavaScript(pageExpression) { [weak self] result, _ in
            guard let self, let text = result as? String, !text.isEmpty, self.accept(text) else { return }
            self.finish(.success(text))
        }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let body = message.body as? String, body.hasPrefix("URL:") {
            if body.contains("aweme") || body.contains("detail") { trace("request \(body.dropFirst(4))") }
            return
        }
        trace("captured response length=\((message.body as? String)?.count ?? -1) prefix=\(((message.body as? String) ?? "").prefix(80))")
        guard let body = message.body as? String, accept(body) else { return }
        finish(.success(body))
    }

    /// Wraps fetch and XMLHttpRequest so responses for matching URLs are posted back to the app.
    private static func interceptorScript(pattern: String) -> String {
        let escaped = pattern.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return """
        (function () {
            if (window.__videoDownHooked) { return; }
            window.__videoDownHooked = true;
            var pattern = "\(escaped)";
            var post = function (text) {
                try { window.webkit.messageHandlers.\(messageName).postMessage(String(text)); } catch (e) {}
            };
            var originalFetch = window.fetch;
            window.fetch = function (input, init) {
                var url = (typeof input === 'string') ? input : ((input && input.url) || '');
                var promise = originalFetch.apply(this, arguments);
                if (String(url).indexOf(pattern) !== -1) {
                    promise.then(function (response) {
                        try { response.clone().text().then(post).catch(function () {}); } catch (e) {}
                    }).catch(function () {});
                }
                return promise;
            };
            // Pages may set responseType to json, arraybuffer or blob, where reading responseText throws.
            var postXHR = function (xhr) {
                try {
                    var type = xhr.responseType;
                    if (type === '' || type === 'text') { post(xhr.responseText); }
                    else if (type === 'json') { post(JSON.stringify(xhr.response)); }
                    else if (type === 'arraybuffer') { post(new TextDecoder().decode(xhr.response)); }
                    else if (type === 'blob' && xhr.response) { xhr.response.text().then(post).catch(function () {}); }
                } catch (e) {}
            };
            var originalOpen = XMLHttpRequest.prototype.open;
            XMLHttpRequest.prototype.open = function (method, url) {
                if (String(url).indexOf(pattern) !== -1) {
                    var xhr = this;
                    this.addEventListener('load', function () { postXHR(xhr); });
                }
                return originalOpen.apply(this, arguments);
            };
        })();
        """
    }
}

/// Copies cookies from the shared WebKit store into the cookie storage URLSession uses, so
/// downloads and API calls carry the session the web view established.
enum CookieSync {
    @MainActor
    static func copyWebViewCookies(matchingHost fragment: String? = nil) async {
        for cookie in await webViewCookies() where fragment == nil || cookie.domain.contains(fragment!) {
            HTTPCookieStorage.shared.setCookie(cookie)
        }
    }

    /// Copies the cookies of `domains` and their subdomains (a site's login session).
    @MainActor
    static func copyWebViewCookies(inDomains domains: [String]) async {
        for cookie in await webViewCookies() where isCookie(cookie, inDomains: domains) {
            HTTPCookieStorage.shared.setCookie(cookie)
        }
    }

    /// Removes the cookies of `domains` and their subdomains from both stores (used for logging out).
    @MainActor
    static func clearCookies(inDomains domains: [String]) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        for cookie in await webViewCookies() where isCookie(cookie, inDomains: domains) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                store.delete(cookie) { continuation.resume() }
            }
        }
        for cookie in HTTPCookieStorage.shared.cookies ?? [] where isCookie(cookie, inDomains: domains) {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }
    }

    /// Whether the cookie is set for one of `domains` or a subdomain: `.x.com` belongs to `x.com`, `netflix.com` does not.
    static func isCookie(_ cookie: HTTPCookie, inDomains domains: [String]) -> Bool {
        let host = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    @MainActor
    private static func webViewCookies() async -> [HTTPCookie] {
        let store = WKWebsiteDataStore.default().httpCookieStore
        return await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
    }
}
