import AppKit
import SwiftUI
import WebKit

/// Top banner that directly loads the dedicated ad landing page hosted on `https://allenit.top/app-ad.html`.
/// - Clicking any external ad link opens it in the system default browser.
/// - Gracefully stays clean if offline or if the page is not yet uploaded.
struct AdBannerView: View {
    static let adLandingURL = URL(string: "https://allenit.top/app-ad.html")!

    var body: some View {
        AdLandingWebView(url: Self.adLandingURL)
            .frame(maxWidth: .infinity)
            .frame(height: 76)
            .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct AdLandingWebView: NSViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(initialHost: url.host?.lowercased())
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsBackForwardNavigationGestures = false

        var req = URLRequest(url: url)
        req.cachePolicy = .reloadRevalidatingCacheData
        req.timeoutInterval = 15
        webView.load(req)
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        // Load once on creation so SwiftUI redraws don't reload the ad page.
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let initialHost: String?

        init(initialHost: String?) {
            self.initialHost = initialHost
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let targetURL = navigationAction.request.url,
                  let scheme = targetURL.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" else {
                decisionHandler(.allow)
                return
            }

            if navigationAction.navigationType == .linkActivated {
                NSWorkspace.shared.open(targetURL)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "https" || scheme == "http" {
                NSWorkspace.shared.open(url)
            }
            return nil
        }
    }
}
