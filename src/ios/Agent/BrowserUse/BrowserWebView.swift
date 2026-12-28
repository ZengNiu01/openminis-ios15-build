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


// MARK: - [T-browser-safari-fallback] Safari 兜底

import SafariServices

/// 某些设备（越狱 jbroot 等）上 WKWebView 根本渲染不出网页。
/// 探测到不可用时，内置浏览器改用 `SFSafariViewController`：它渲染在 Safari
/// 自己的进程里，jbroot 影响不到。正常的 iOS 15 设备探测通过，永远走原来的
/// WKWebView，行为不变。
@MainActor
final class BrowserSafariFallback: ObservableObject {
    static let shared = BrowserSafariFallback()
    private static let defaultsKey = "browser.safariFallback.v1"

    /// true = WKWebView 不可用，内置浏览器走 Safari 兜底。
    @Published private(set) var isActive: Bool =
        UserDefaults.standard.bool(forKey: BrowserSafariFallback.defaultsKey)

    private var probing = false
    private var probeView: WKWebView?
    private var probeDelegate: SafariProbeDelegate?

    private init() {}

    /// 首次打开浏览器时探测一次：加载本地 HTML，3 秒内没完成就判定不可用。
    /// 只探测一次并缓存结果，之后不再影响正常设备。
    func probeIfNeeded() {
        guard !isActive, !probing else { return }
        probing = true
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        probeView = view
        let delegate = SafariProbeDelegate { [weak self] ok in
            Task { @MainActor in
                guard let self, self.probing else { return }
                self.probing = false
                self.probeView = nil
                self.probeDelegate = nil
                if !ok { self.activate() }
            }
        }
        probeDelegate = delegate
        view.navigationDelegate = delegate
        view.loadHTMLString("<html><body>minis</body></html>", baseURL: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            Task { @MainActor in
                guard let self, self.probing else { return }
                self.probing = false
                self.probeView = nil
                self.probeDelegate = nil
                // 超时不算不可用：既没成功回调也没失败回调，多半是探测本身不具代表性。
            }
        }
    }

    /// [T-browser-safari-fallback] 真实导航成功过 → WKWebView 可用，清掉兜底标记。
    func noteRealNavigationSucceeded() {
        guard isActive else { return }
        isActive = false
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }

    func activate() {
        guard !isActive else { return }
        isActive = true
        UserDefaults.standard.set(true, forKey: Self.defaultsKey)
    }

    /// 调试 / 重置用。
    func reset() {
        isActive = false
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }
}

/// 探测用的导航代理：didFinish → 可用，任何失败 / 进程终止 → 不可用。
private final class SafariProbeDelegate: NSObject, WKNavigationDelegate {
    private let done: (Bool) -> Void
    private var finished = false

    init(done: @escaping (Bool) -> Void) { self.done = done }

    private func finish(_ ok: Bool) {
        guard !finished else { return }
        finished = true
        done(ok)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(false)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(false) }
}

/// [T-browser-safari-fallback] 把 `SFSafariViewController` 嵌进 SwiftUI。
/// 每次网址变化都换一个新的控制器（SFSafariViewController 不支持换 URL）。
struct SafariBrowserView: UIViewControllerRepresentable {
    let url: URL?

    final class Coordinator {
        var loaded: URL?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        guard let url, context.coordinator.loaded != url else { return }
        context.coordinator.loaded = url
        for child in host.children {
            child.willMove(toParent: nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
        let vc = SFSafariViewController(url: url)
        host.addChild(vc)
        vc.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.addSubview(vc.view)
        NSLayoutConstraint.activate([
            vc.view.leadingAnchor.constraint(equalTo: host.view.leadingAnchor),
            vc.view.trailingAnchor.constraint(equalTo: host.view.trailingAnchor),
            vc.view.topAnchor.constraint(equalTo: host.view.topAnchor),
            vc.view.bottomAnchor.constraint(equalTo: host.view.bottomAnchor),
        ])
        vc.didMove(toParent: host)
    }
}


// MARK: - [T-ios16-webcontent-jbroot] UIWebView 探测

/// 在 WKWebView 起不来的设备（jbroot）上，验证 in-process 的 `UIWebView`
/// 能不能加载页面并执行 JS。只做探测，不接自动化；结果写日志。
@MainActor
final class UIWebViewProbe: NSObject, UIWebViewDelegate {
    static let shared = UIWebViewProbe()
    private(set) var canRender = false
    private(set) var canRunJS = false
    private(set) var finished = false
    private var view: UIWebView?
    private var started = false

    func probe(timeout: TimeInterval = 4) {
        guard !started else { return }
        started = true
        let v = UIWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view = v
        v.delegate = self
        v.loadHTMLString("<html><body><p id='t'>minis</p></body></html>", baseURL: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, !self.finished else { return }
            self.finished = true
            AppLogger(category: "UIWebViewProbe").info("[UIWebViewProbe] timeout render=false js=false")
        }
    }

    func webViewDidFinishLoad(_ webView: UIWebView) {
        guard !finished else { return }
        finished = true
        canRender = true
        let r = webView.stringByEvaluatingJavaScript(from: "document.getElementById('t').textContent")
        canRunJS = (r == "minis")
        AppLogger(category: "UIWebViewProbe").info("[UIWebViewProbe] render=\(canRender) js=\(canRunJS) result=\(r ?? "nil")")
    }

    func webView(_ webView: UIWebView, didFailLoadWithError error: Error?) {
        guard !finished else { return }
        finished = true
        AppLogger(category: "UIWebViewProbe").info("[UIWebViewProbe] fail \(error?.localizedDescription ?? "unknown")")
    }
}
