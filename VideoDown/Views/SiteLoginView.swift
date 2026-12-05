import SwiftUI
import WebKit

/// Logs the user into a site (Instagram, X) in a web view and hands the session cookies to the app's HTTP client.
struct SiteLoginView: View {
    let site: SiteSession
    var onFinished: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var loginDetected = false
    @State private var finishing = false

    var body: some View {
        NavigationStack {
            LoginWebView(site: site, loginDetected: $loginDetected)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(site.platform.displayName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { finish() }
                    }
                }
                .onChange(of: loginDetected) { _, detected in
                    if detected { finish() }
                }
        }
    }

    private func finish() {
        guard !finishing else { return }
        finishing = true
        Task {
            await site.adoptWebViewSession()
            onFinished()
            dismiss()
        }
    }
}

private struct LoginWebView: UIViewRepresentable {
    let site: SiteSession
    @Binding var loginDetected: Bool

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = site.userAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        // Single-page logins (X) set the session cookie without loading a new page, so watch the cookies too.
        configuration.websiteDataStore.httpCookieStore.add(context.coordinator)
        webView.load(URLRequest(url: site.loginURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(site: site, loginDetected: $loginDetected)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
        private let site: SiteSession
        private let loginDetected: Binding<Bool>

        init(site: SiteSession, loginDetected: Binding<Bool>) {
            self.site = site
            self.loginDetected = loginDetected
        }

        private func checkForSession(in store: WKHTTPCookieStore) {
            store.getAllCookies { [site, loginDetected] cookies in
                if cookies.contains(where: site.isSessionCookie) {
                    DispatchQueue.main.async { loginDetected.wrappedValue = true }
                }
            }
        }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            checkForSession(in: cookieStore)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            checkForSession(in: webView.configuration.websiteDataStore.httpCookieStore)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            // Sites try to hand over to their app or to Safari (twitter://, x-safari-https://); stay in the web view.
            let scheme = navigationAction.request.url?.scheme?.lowercased() ?? ""
            decisionHandler(["http", "https", "about", "blob", "data"].contains(scheme) ? .allow : .cancel)
        }

        /// "Continue with Google / Apple" opens a popup window that reports back to the login page, so it
        /// needs a real child web view on top of the page; it closes itself when the sign-in is done.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            let popup = WKWebView(frame: webView.bounds, configuration: configuration)
            popup.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            popup.customUserAgent = webView.customUserAgent
            popup.navigationDelegate = self
            popup.uiDelegate = self
            webView.addSubview(popup)
            return popup
        }

        func webViewDidClose(_ webView: WKWebView) {
            // Only popups go away; the login page itself stays until the sheet closes.
            if webView.superview is WKWebView {
                webView.removeFromSuperview()
            }
        }
    }
}
