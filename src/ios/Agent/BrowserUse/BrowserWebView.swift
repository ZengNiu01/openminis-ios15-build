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

    // A previous process's failure must never disable a new renderer.
    @Published private(set) var isActive = false
    @Published private(set) var status = "尚未检测"
    private var settled = false
    private var probe: WKWebView?
    private var delegate: SafariProbeDelegate?

    private init() {
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }

    private func clearProbe() {
        probe?.navigationDelegate = nil
        probe?.stopLoading()
        probe = nil
        delegate = nil
    }

    func backgrounded() {
        guard probe != nil else { return }
        clearProbe()
        status = "已暂停，等待前台重试"
    }

    func probeIfNeeded() {
        guard !settled, probe == nil, UIApplication.shared.applicationState == .active else { return }
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 8, height: 8), configuration: WKWebViewConfiguration())
        probe = view
        status = "正在检测本地 HTML"
        let listener = SafariProbeDelegate { [weak self, weak view] result in
            guard let self, let view, self.probe === view else { return }
            guard UIApplication.shared.applicationState == .active else { self.backgrounded(); return }
            self.clearProbe()
            switch result {
            case .success: self.noteRealNavigationSucceeded()
            case .terminated: self.activate()
            case .uncertain(let reason): self.status = reason
            }
            let pid = ProcessInfo.processInfo.processIdentifier
            AppLogger(category: "BrowserProbe").info("[WKProbe] pid=\(pid) \(self.status)")
        }
        delegate = listener
        view.navigationDelegate = listener
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak listener] in
            listener?.finish(.uncertain("本地检测超时，未切换浏览器"))
        }
        view.loadHTMLString("<html><body>minis</body></html>", baseURL: nil)
    }

    func noteRealNavigationSucceeded() {
        clearProbe()
        settled = true
        isActive = false
        status = "WKWebView 可用"
    }

    func activate() {
        clearProbe()
        settled = true
        isActive = true
        status = "网页进程已终止；本次使用 Safari"
    }

    func reset() {
        clearProbe()
        settled = false
        isActive = false
        status = "已重置，等待检测"
    }
}

@MainActor
private final class SafariProbeDelegate: NSObject, WKNavigationDelegate {
    enum Result { case success, terminated, uncertain(String) }
    private let done: (Result) -> Void
    init(done: @escaping (Result) -> Void) { self.done = done }
    func finish(_ value: Result) { done(value) }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript("6*7") { [weak self] value, error in
            let ok = error == nil && (value as? NSNumber)?.intValue == 42
            self?.finish(ok ? .success : .uncertain("本地 HTML 成功，脚本未通过"))
        }
    }
    private func fail(_ error: Error) {
        let e = error as NSError
        if e.domain == WKError.errorDomain && e.code == WKError.Code.webContentProcessTerminated.rawValue {
            finish(.terminated)
        } else {
            finish(.uncertain("本地导航未完成 (\(e.code))"))
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(.terminated) }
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
        guard context.coordinator.loaded != url || host.children.isEmpty else { return }
        context.coordinator.loaded = url
        for child in host.children {
            child.willMove(toParent: nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
        let vc: UIViewController
        if let url, let scheme = url.scheme?.lowercased(),
           ["http", "https"].contains(scheme), url.host?.isEmpty == false {
            vc = SFSafariViewController(url: url)
        } else {
            vc = UIViewController()
            let label = UILabel()
            label.numberOfLines = 0
            label.textAlignment = .center
            label.text = "Safari 仅支持 HTTP / HTTPS 网页。\n本地资源需要内置浏览器。"
            vc.view = label
        }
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
