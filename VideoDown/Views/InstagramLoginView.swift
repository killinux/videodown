import SwiftUI
import WebKit

/// Logs the user into Instagram in a web view and hands the session cookies to the app's HTTP client.
struct InstagramLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var loginDetected = false
    var onFinished: () -> Void

    var body: some View {
        NavigationStack {
            LoginWebView(loginDetected: $loginDetected)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Instagram")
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
        Task {
            await CookieSync.copyWebViewCookies(matchingHost: "instagram.com")
            onFinished()
            dismiss()
        }
    }
}

private struct LoginWebView: UIViewRepresentable {
    @Binding var loginDetected: Bool

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = InstagramExtractor.mobileUserAgent
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: URL(string: "https://www.instagram.com/accounts/login/")!))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(loginDetected: $loginDetected)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let loginDetected: Binding<Bool>

        init(loginDetected: Binding<Bool>) {
            self.loginDetected = loginDetected
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [loginDetected] cookies in
                let loggedIn = cookies.contains { $0.domain.contains("instagram.com") && $0.name == "sessionid" && !$0.value.isEmpty }
                if loggedIn {
                    DispatchQueue.main.async { loginDetected.wrappedValue = true }
                }
            }
        }
    }
}
