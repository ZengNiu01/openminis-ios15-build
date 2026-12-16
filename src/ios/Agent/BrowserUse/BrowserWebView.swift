import SwiftUI
import UIKit
import WebKit

/// UIViewRepresentable wrapper that displays a `BrowserUseManager`'s WKWebView.
struct BrowserWebView: UIViewRepresentable {
    @ObservedObject var manager: BrowserUseManager

    func makeUIView(context: Context) -> BrowserWebViewContainer {
        BrowserWebViewContainer(webView: manager.webView)
    }

    func updateUIView(_ uiView: BrowserWebViewContainer, context: Context) {
        // WebContent termination makes the old WKWebView permanently unusable.
        // Keep the SwiftUI identity, but replace its child for the same tab.
        uiView.setWebView(manager.webView)
    }
}

/// Stable host for a WKWebView that may be replaced after process termination.
/// The host owns only the current child and never retains the manager.
final class BrowserWebViewContainer: UIView {
    private weak var displayedWebView: WKWebView?

    init(webView: WKWebView) {
        super.init(frame: .zero)
        setWebView(webView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setWebView(_ webView: WKWebView) {
        guard displayedWebView !== webView else { return }
        displayedWebView?.removeFromSuperview()
        displayedWebView = webView
        webView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
}
