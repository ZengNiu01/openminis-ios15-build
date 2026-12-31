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
/// 管理的界面里。正常的 iOS 15 设备探测通过，仍走原来的
/// WKWebView，行为不变。
@MainActor
final class BrowserSafariFallback: ObservableObject {
    static let shared = BrowserSafariFallback()
    private static let defaultsKey = "browser.safariFallback.v1"

    // A previous process's failure must never disable a new renderer.
    @Published private(set) var isActive = false
    @Published private(set) var status = "尚未检测"
    private(set) var presentationCount = 0
    private(set) var initialLoadStatus = "未创建 Safari 控制器"
    private var latestSheet: UUID?
    func recordPresentation(_ id: UUID) {
        latestSheet = id
        presentationCount += 1
        initialLoadStatus = "已创建，尚未收到初始加载结果"
    }
    func recordInitialLoad(_ id: UUID, succeeded: Bool) {
        guard id == latestSheet else { return }
        initialLoadStatus = succeeded ? "初始加载成功" : "初始加载失败"
    }
    private var lastProbe = "本次运行尚无本地探测记录"
    var localProbeSummary: String { delegate?.summary ?? lastProbe }
    enum PreviewReadiness: Equatable { case unknown, probing, ready, unavailable }
    var previewReadiness: PreviewReadiness {
        if isActive { return .unavailable }
        if settled { return .ready }
        return probe == nil ? .unknown : .probing
    }

    // One broken local page does not prove that every site needs Safari.
    // Require a fresh check on the next local preview, never inside the callback.
    func invalidateLocalReadiness() {
        guard !isActive else { return }
        settled = false
        status = "本地网页进程已退出，等待重新检测"
    }

    private var settled = false
    private var probe: WKWebView?
    private var delegate: SafariProbeDelegate?

    private init() {
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }

    @Published private(set) var probeRevision = 0
    private func clearProbe() {
        if probe != nil { probeRevision &+= 1 }
        if let delegate { lastProbe = delegate.summary }
        probe?.navigationDelegate = nil
        probe?.stopLoading()
        probe = nil
        delegate = nil
    }

    func backgrounded() {
        guard probe != nil else { return }
        delegate?.mark("已暂停")
        clearProbe()
        status = "已暂停，等待前台重试"
    }

    func probeIfNeeded() {
        guard !settled, probe == nil, UIApplication.shared.applicationState == .active else { return }
        WebKitEnvironmentSanitizer.apply()
        let view = WebKitContainerEnvironment.withRealContainerEnvironment {
            WKWebView(frame: CGRect(x: 0, y: 0, width: 8, height: 8), configuration: WKWebViewConfiguration())
        }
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
        WebKitContainerEnvironment.withRealContainerEnvironment {
            _ = view.loadHTMLString("<html><body>minis</body></html>", baseURL: nil)
        }
    }

    func noteRealNavigationSucceeded() {
        delegate?.mark("实际导航成功，取消探测")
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
        delegate?.mark("手动重置，中止探测")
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
    private let start = ProcessInfo.processInfo.systemUptime
    private let stamp = ISO8601DateFormatter().string(from: Date())
    private var marks = ["发起 0ms"]
    private var finished = false
    var summary: String { stamp + " · " + marks.joined(separator: " → ") }
    func mark(_ label: String) {
        guard !finished else { return }
        let milliseconds = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
        marks.append("\(label) \(milliseconds)ms")
    }
    func finish(_ value: Result) {
        guard !finished else { return }
        switch value {
        case .success: mark("脚本返回 42")
        case .terminated: mark("收到进程终止信号")
        case .uncertain(let reason): mark(reason)
        }
        finished = true
        done(value)
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { mark("开始导航") }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { mark("提交") }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        mark("HTML 完成，开始脚本")
        webView.evaluateJavaScript("6*7") { [weak self] value, error in
            let ok = error == nil && (value as? NSNumber)?.intValue == 42
            if let error { self?.mark("脚本错误码 \((error as NSError).code)") }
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

/// SafariServices owns its presentation and its bars. Never add it to the
/// resizable WKWebView host or rebuild it on observed tab/keyboard updates.
struct SafariBrowserView: UIViewControllerRepresentable {
    struct Request: Identifiable {
        let id = UUID()
        let url: URL

        init?(_ candidate: URL?) {
            guard let url = candidate, let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), url.host?.isEmpty == false else { return nil }
            self.url = url
        }
    }

    let request: Request
    @Environment(\.dismiss) private var dismiss

    @MainActor final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let token = UUID()
        func safariViewController(_ controller: SFSafariViewController, didCompleteInitialLoad didLoadSuccessfully: Bool) {
            BrowserSafariFallback.shared.recordInitialLoad(token, succeeded: didLoadSuccessfully)
        }
        let done: () -> Void
        init(done: @escaping () -> Void) { self.done = done }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) { done() }
    }

    func makeCoordinator() -> Coordinator { Coordinator { dismiss() } }
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let url = request.url
        let controller = SFSafariViewController(url: url)
        BrowserSafariFallback.shared.recordPresentation(context.coordinator.token)
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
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
