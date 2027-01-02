//
//  WebPreviewSheet.swift
//  MinisApp
//
//  Chat previews share the same admission and teardown logic, not a tab.
//

import SwiftUI
import UIKit
import WebKit

@MainActor
final class WebViewHolder: NSObject, ObservableObject {
    // A native stopped/error screen must not own a replacement WKWebView.
    @Published private(set) var webView: WKWebView?
    let originalURL: URL
    let localFile: Bool
    @Published private(set) var isChecking = false
    private let traceID = String(UUID().uuidString.prefix(8))
    @Published private(set) var generation = 0
    @Published var pageTitle: String = ""
    @Published var currentURL: String = ""
    @Published var isLoading: Bool = false
    @Published var hasCommittedContent = false
    /// [T-ios-webview-error-ui] Non-nil when the current navigation failed
    /// (DNS/host/offline/timeout/TLS). The hosting view shows a Safari-style
    /// error overlay + Retry. Cleared when a load starts or finishes.
    @Published var loadError: WebLoadError?

    private var observations: [NSKeyValueObservation] = []

    /// Pending navigation request — deferred until `startIfNeeded()` is
    /// called by the hosting SwiftUI view in `.onAppear`. See the comment
    /// inside `startIfNeeded()` for why we can't load at init-time.
    private var pendingURL: URL?
    private var didStart = false
    private var windowWaitRetries = 0
    private var startGeneration = UUID()
    private var attachmentCheckScheduled = false

    init(url: URL, localFile: Bool) {
        originalURL = url
        self.localFile = localFile
        super.init()
        pendingURL = url
    }

    private func trace(_ event: String) {
        let kind = localFile ? "local" : "web"
        BrowserResourceMonitor.shared.recordLifecycleEvent(
            "manager=preview-\(traceID) webViewGeneration=\(generation) event=preview-\(kind)-\(event)")
    }

    func prepare() {
        guard webView == nil, loadError == nil, !isChecking,
              UIApplication.shared.applicationState == .active else { return }
        let fallback = BrowserSafariFallback.shared
        if localFile && fallback.previewReadiness == .unknown {
            fallback.probeIfNeeded()
        }
        if localFile && fallback.previewReadiness == .probing {
            isChecking = true
            return
        }
        admit()
    }

    func probeChanged() {
        guard isChecking, BrowserSafariFallback.shared.previewReadiness != .probing else { return }
        isChecking = false
        if UIApplication.shared.applicationState == .active { admit() }
    }

    func blockPreview() {
        releasePreview()
        trace("blocked")
        let message = localFile ? "内置浏览器未通过检测，已暂停本地网页加载。" : BrowserSafariFallback.shared.status
        loadError = WebLoadError(title: "未启动网页预览", message: message,
                                 systemImage: "exclamationmark.triangle", failedURL: originalURL)
    }

    private func admit() {
        guard webView == nil, loadError == nil else { return }
        let fallback = BrowserSafariFallback.shared
        guard !fallback.isActive, !localFile || (originalURL.isFileURL && fallback.previewReadiness == .ready) else {
            blockPreview()
            return
        }
        WebKitEnvironmentSanitizer.apply()
        let config = Self.makeConfiguration(localFile: localFile)
        let view = WebKitContainerEnvironment.withRealContainerEnvironment {
            WKWebView(frame: .zero, configuration: config)
        }
        wire(view, localFile: localFile)
        generation &+= 1
        isLoading = true
        webView = view
        trace("created")
    }

    /// Same configuration as the first view: shared process pool and default
    /// data store keep cookies, localStorage and HSTS state across a rebuild.
    private static func makeConfiguration(localFile: Bool) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        // Match BrowserUseManager verbatim: shared process pool, default
        // data store, JS on, fullscreen enabled. This keeps the in-chat
        // preview in the same session (cookies, localStorage, HSTS state)
        // as the right-toolbar Open Browser and every agent tab.
        config.processPool = BrowserUseManager.sharedProcessPool
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        if #available(iOS 15.4, *) {
            config.preferences.isElementFullscreenEnabled = true
        }
        config.setURLSchemeHandler(BrowserUseManager.sharedMinisSchemeHandler, forURLScheme: "minis")

        // Bridge JS window.print() to the native print dialog, matching
        // BrowserUseManager so minis:// HTML opened from chat (which routes
        // through this holder, not the agent browser) can print too.
        config.userContentController.addUserScript(BrowserUseManager.printBridgeScript())

        if localFile {
            let prefs = config.preferences
            // [T-ios-mac-uncaught-nsexception] Both keys are UNDOCUMENTED WKPreferences
            // KVC keys. A raw setValue:forKey: throws NSUnknownKeyException the moment a
            // WebKit release stops backing one — uncatchable from Swift, so it terminates
            // the process. The sibling key below was already routed through the guard;
            // this one was not, which is the whole hazard (same object, same risk, one
            // line apart). Same treatment for both: keep the behaviour, survive removal.
            SafeKVCSetTrue.apply(prefs, key: "allowFileAccessFromFileURLs")
            SafeKVCSetTrue.apply(prefs, key: "allowUniversalAccessFromFileURLs")
        }
        return config
    }

    /// One wiring path for the initial view and for a post-termination rebuild.
    private func wire(_ view: WKWebView, localFile: Bool) {
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.allowsBackForwardNavigationGestures = true

        // [T-ios-webview-error-ui] The holder is its own navigation delegate so
        // it can both keep the existing non-http scheme hand-off AND capture
        // load failures into `loadError` for the error overlay.
        view.navigationDelegate = self

        // [T-ios-js-dialogs-256] Without a uiDelegate WebKit silently discards
        // alert()/confirm()/prompt(): confirm() returns false and prompt()
        // returns null with nothing shown. This is a user-driven preview, so
        // the dialogs are presented for real and the page waits for the answer.
        // (The agent browser deliberately does NOT do this — see
        // BrowserUseManager's WKUIDelegate.)
        view.uiDelegate = self

        // Receive the window.print() bridge message. Weak proxy avoids a
        // retain cycle (controller → holder → webView → configuration → controller).
        view.configuration.userContentController.add(
            WeakScriptMessageHandler(self),
            name: BrowserUseManager.printMessageHandlerName
        )

        // Follow whatever the user picked in Browser Settings, using the
        // same UserDefaults keys as `BrowserTabPool.init`. Without this
        // the preview uses the default Mac Catalyst desktop UA, which
        // fingerprints as a different client than the agent/toolbar
        // browser and produces inconsistent cookie state across sessions.
        if !localFile {
            let defaults = UserDefaults.standard
            let profile: UserAgentProfile = {
                if let raw = defaults.string(forKey: "BrowserUserAgentProfile"),
                   let p = UserAgentProfile(rawValue: raw) { return p }
                return .mobileSafari
            }()
            let ua: String? = {
                if profile == .custom {
                    let custom = defaults.string(forKey: "BrowserCustomUserAgentString") ?? ""
                    return custom.isEmpty ? nil : custom
                }
                return profile.userAgentString
            }()
            if let ua {
                view.customUserAgent = ua
            }
        }

        observations = [
            view.observe(\.title) { [weak self] wv, _ in
                DispatchQueue.main.async { [weak self, weak wv] in
                    guard let self, let wv, self.webView === wv else { return }
                    if let title = wv.title, !title.isEmpty { self.pageTitle = title }
                }
            },
            view.observe(\.url) { [weak self] wv, _ in
                DispatchQueue.main.async { [weak self, weak wv] in
                    guard let self, let wv, self.webView === wv else { return }
                    self.currentURL = wv.url?.absoluteString ?? ""
                }
            },
            view.observe(\.isLoading) { [weak self] wv, _ in
                DispatchQueue.main.async { [weak self, weak wv] in
                    guard let self, let wv, self.webView === wv else { return }
                    self.isLoading = wv.isLoading
                }
            }
        ]
    }

    func releasePreview() {
        isChecking = false
        startGeneration = UUID()
        attachmentCheckScheduled = false
        windowWaitRetries = 0
        didStart = false
        isLoading = false
        hasCommittedContent = false
        guard let view = webView else { return }
        // Revoke callback ownership before stopping a pending load.
        view.navigationDelegate = nil
        view.uiDelegate = nil
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        view.configuration.userContentController.removeScriptMessageHandler(forName: BrowserUseManager.printMessageHandlerName)
        webView = nil
        view.stopLoading()
        trace("released")
    }

    /// Start the deferred navigation. Must be called from the hosting
    /// view's `.onAppear`. The load itself is further delayed (polling
    /// every 50ms, up to ~4s) until `webView.window != nil`.
    ///
    /// Rationale: when the preview is presented via `.sheet(item:)` from
    /// inside a `.fullScreenCover` (the iSH terminal → `minis-open` flow
    /// on Mac Catalyst), SwiftUI attaches the webview to a superview
    /// before attaching it to a window. A WKWebView that calls `load()`
    /// while detached from a window enters a pathological state: WebKit
    /// fires `didFinish` on a stub page and then keeps re-issuing the
    /// original `http://…` request in a ~20ms loop, which users see as
    /// the sheet being stuck on a perpetual spinner. Waiting for window
    /// attachment avoids that branch and works identically on regular
    /// sheets (where `window` is already non-nil at `onAppear` time).
    func startIfNeeded() {
        guard !didStart, loadError == nil, let webView, let url = pendingURL else { return }
        guard !BrowserSafariFallback.shared.isActive else {
            blockPreview()
            return
        }
        // A WKWebView must be attached to a live window before its first load.
        // If SwiftUI has not completed sheet attachment, keep waiting and leave
        // the visible loading state intact. The old timeout forced a detached
        // load after ~2s, which could produce a blank/stub page and no delegate
        // failure callback. A later onAppear/update retries this safely.
        guard webView.window != nil else {
            guard !attachmentCheckScheduled else { return }
            windowWaitRetries += 1
            if windowWaitRetries <= 80 { // ~4s, covers nested sheet animation
                attachmentCheckScheduled = true
                let generation = startGeneration
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    guard let self, self.startGeneration == generation else { return }
                    self.attachmentCheckScheduled = false
                    self.startIfNeeded()
                }
            } else {
                isLoading = false
                loadError = WebLoadError(
                    title: "网页暂未就绪",
                    message: "内置网页视图尚未挂载完成，请点击重试。",
                    systemImage: "rectangle.badge.exclamationmark",
                    failedURL: url
                )
            }
            return
        }
        didStart = true
        isLoading = true
        trace("load")
        WebKitContainerEnvironment.withRealContainerEnvironment { performLoad(url: url) }
    }

    private func performLoad(url: URL) {
        guard let webView else { return }
        isLoading = true
        loadError = nil  // [T-ios-webview-error-ui] clear stale error on (re)load
        let requestURL = ChatLinkURLNormalizer.normalize(url) ?? url
        if localFile {
            loadLocalFileBypassingCache(originalURL)
        } else {
            var request = URLRequest(url: requestURL)
            request.cachePolicy = .useProtocolCachePolicy
            request.timeoutInterval = 60
            webView.load(request)
        }
    }

    /// [T-ios-webview-error-ui] Retry the URL that failed (or reload current).
    /// Used by the error overlay's "Try Again".
    func retryFailedLoad() {
        guard !isChecking else { return }
        if BrowserSafariFallback.shared.isActive { blockPreview(); return }
        if !localFile, let failed = loadError?.failedURL { pendingURL = failed }
        loadError = nil
        if webView == nil {
            prepare()
            return
        }
        didStart = false
        windowWaitRetries = 0
        startGeneration = UUID()
        attachmentCheckScheduled = false
        startIfNeeded()
    }

    /// Load a local file while bypassing WebKit's cache.
    ///
    /// [T-ios-file-preview-stale-cache] When the agent rewrites a file in place
    /// (e.g. `pull_exec.py`, or an HTML report regenerated several times), the
    /// on-disk bytes change but the file:// URL string does not. WKWebView with a
    /// shared process pool + the persistent `.default()` website data store
    /// (see init) serves the previously cached body for that same file:// URL, so
    /// re-opening the preview shows an earlier version. `loadFileURL` offers no
    /// cache-policy control, so use `loadFileRequest` with
    /// `.reloadIgnoringLocalCacheData` to force WebKit to re-read the file from
    /// disk every time the preview is presented. Available iOS 15+.
    private func loadLocalFileBypassingCache(_ url: URL) {
        guard let webView, url.isFileURL else { return }
        let readAccess = originalURL.deletingLastPathComponent()
        if #available(iOS 15.0, *) {
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            webView.loadFileRequest(req, allowingReadAccessTo: readAccess)
        } else {
            webView.loadFileURL(url, allowingReadAccessTo: readAccess)
        }
    }

    func reload() {
        guard let webView, didStart, webView.window != nil, let url = webView.url,
              loadError == nil else { retryFailedLoad(); return }
        WebKitContainerEnvironment.withRealContainerEnvironment {
            if localFile && url.isFileURL { loadLocalFileBypassingCache(url) }
            else { _ = webView.reload() }
        }
    }
    func stopLoading() {
        startGeneration = UUID()
        attachmentCheckScheduled = false
        isLoading = false
        webView?.stopLoading()
    }

    /// Toggle desktop-mode UA for this preview session only. Does not touch
    /// UserDefaults — the next time the preview is opened it returns to the
    /// user's configured Browser Settings profile. Reloads the page so the
    /// server-side UA sniffing actually re-runs.
    func setDesktopMode(_ enabled: Bool) {
        guard let webView else { return }
        if enabled {
            webView.customUserAgent = UserAgentProfile.desktopSafari.userAgentString
        } else {
            let defaults = UserDefaults.standard
            let profile: UserAgentProfile = {
                if let raw = defaults.string(forKey: "BrowserUserAgentProfile"),
                   let p = UserAgentProfile(rawValue: raw) { return p }
                return .mobileSafari
            }()
            if profile == .custom {
                let custom = defaults.string(forKey: "BrowserCustomUserAgentString") ?? ""
                webView.customUserAgent = custom.isEmpty ? nil : custom
            } else {
                webView.customUserAgent = profile.userAgentString
            }
        }
        reload()
    }
}

// MARK: - window.print() bridge

extension WebViewHolder {
    /// Present the system print dialog for the current page. Called both by
    /// the JS `window.print()` bridge and the preview "More" menu's Print item.
    func printPage() {
        guard let webView else { return }
        PrintHelper.printWebView(webView, jobName: pageTitle)
    }
}

extension WebViewHolder: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let webView, message.webView === webView,
              message.name == BrowserUseManager.printMessageHandlerName else { return }
        printPage()
    }
}

// MARK: - Shared "More" menu

/// The "..." menu shared between the sheet and fullscreen previews.
/// `url` is the original tap target (used for share / open-in-Safari /
/// copy-link). `desktopMode` is a per-preview toggle; flipping it calls
/// `holder.setDesktopMode(...)` and reloads.
struct WebPreviewMoreMenu: View {
    let url: URL
    @ObservedObject var holder: WebViewHolder
    let allowOpenInSafari: Bool
    @Binding var desktopMode: Bool
    @Binding var showShareSheet: Bool
    /// When non-nil, the menu shows an "Expand" entry that calls this. Sheet
    /// preview wires it up; fullscreen passes nil so the entry is hidden.
    var onExpand: (() -> Void)? = nil
    /// Inverse of `onExpand` — fullscreen preview wires it up to return to
    /// the sheet presentation. Sheet preview passes nil.
    var onCollapse: (() -> Void)? = nil
    /// Only the minis:// HTML preview wires this up — it triggers the
    /// existing `WebAppAddToHomeSheet` flow. http(s) previews pass nil so
    /// the entry is hidden (Safari shortcut sheets aren't reachable from
    /// inside our app anyway).
    var onAddToHomeScreen: (() -> Void)? = nil

    var body: some View {
        Menu {
            if holder.isLoading {
                Button {
                    holder.stopLoading()
                } label: {
                    Label(AppLocalized("Stop"), systemImage: "xmark.circle")
                }
            } else {
                Button {
                    holder.reload()
                } label: {
                    Label(AppLocalized("Reload"), systemImage: "arrow.clockwise")
                }
            }
            if let onExpand {
                Button {
                    onExpand()
                } label: {
                    Label(AppLocalized("Fullscreen"), systemImage: "arrow.up.left.and.arrow.down.right")
                }
            }
            if let onCollapse {
                Button {
                    onCollapse()
                } label: {
                    Label(AppLocalized("Exit Fullscreen"), systemImage: "arrow.down.right.and.arrow.up.left")
                }
            }
            if let onAddToHomeScreen {
                Button {
                    onAddToHomeScreen()
                } label: {
                    Label(AppLocalized("Add to Home Screen"), systemImage: "rectangle.stack.badge.plus")
                }
            }
            Button {
                desktopMode.toggle()
                holder.setDesktopMode(desktopMode)
            } label: {
                if desktopMode {
                    Label(AppLocalized("Request Mobile Site"), systemImage: "iphone")
                } else {
                    Label(AppLocalized("Request Desktop Site"), systemImage: "desktopcomputer")
                }
            }
            if allowOpenInSafari {
                Button {
                    UIApplication.shared.open(url)
                } label: {
                    Label(AppLocalized("Open in Safari"), systemImage: "safari")
                }
            }
            Button {
                holder.printPage()
            } label: {
                Label(AppLocalized("Print"), systemImage: "printer")
            }
            Button {
                showShareSheet = true
            } label: {
                Label(AppLocalized("Share"), systemImage: "square.and.arrow.up")
            }
            Button {
                UIPasteboard.general.string = url.absoluteString
            } label: {
                Label(AppLocalized("Copy Link"), systemImage: "doc.on.doc")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }
}

// MARK: - Navigation delegate (scheme hand-off + error capture)

extension WebViewHolder: WKNavigationDelegate {
    /// Prevents non-http schemes from loading inside the webview.
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard webView === self.webView, let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased() else {
            decisionHandler(.cancel); return
        }
        if scheme == "file" && !localFile {
            decisionHandler(.cancel); return
        }
        if scheme == "minis" {
            let resources: Set<String> = ["workspace", "attachments", "offloads", "browser", "shared", "memory", "skills", "mounts"]
            guard let host = url.host?.lowercased(), resources.contains(host) else {
                decisionHandler(.cancel); return
            }
        } else if !["http", "https", "about", "blob", "file"].contains(scheme) {
            // A page is not permission to trigger arbitrary host app actions.
            if navigationAction.navigationType == .linkActivated,
               ["mailto", "tel", "sms", "maps"].contains(scheme) {
                UIApplication.shared.open(url)
            }
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        if !localFile, let last = webView.url, let scheme = last.scheme?.lowercased(),
           ["http", "https"].contains(scheme), last.host?.isEmpty == false { pendingURL = last }
        trace(hasCommittedContent ? "terminated-after-commit" : "terminated-before-commit")
        releasePreview()
        if localFile { BrowserSafariFallback.shared.invalidateLocalReadiness() }
        loadError = WebLoadError(title: AppLocalized("页面已停止"),
                                 message: "网页内容进程已退出，已停止自动重载。",
                                 systemImage: "exclamationmark.triangle", failedURL: pendingURL)
    }

    private func handleTermination(_ error: Error, in view: WKWebView) -> Bool {
        let e = error as NSError
        guard e.domain == WKError.errorDomain, e.code == WKError.Code.webContentProcessTerminated.rawValue else { return false }
        webViewWebContentProcessDidTerminate(view)
        return true
    }

    // [T-ios-webview-error-ui] Surface load failures as a Safari-style error overlay
    // instead of a blank page. `didFailProvisionalNavigation` covers the
    // common ones the user reported (DNS not found, host unreachable, offline,
    // timeout — the server response never arrives); `didFail` covers failures
    // after a response started. A real load starting/finishing clears it.
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        isLoading = true
        hasCommittedContent = false
        if loadError != nil { loadError = nil }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        hasCommittedContent = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        isLoading = false
        loadError = nil
    }

    func webView(_ webView: WKWebView,
                 didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        guard webView === self.webView, !handleTermination(error, in: webView) else { return }
        guard let failure = WebLoadError(error: error, failedURL: webView.url ?? pendingURL) else { return }
        isLoading = false
        loadError = failure
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView, !handleTermination(error, in: webView) else { return }
        guard let failure = WebLoadError(error: error, failedURL: webView.url ?? pendingURL) else { return }
        isLoading = false
        loadError = failure
    }
}

// MARK: - JS dialogs (alert / confirm / prompt)

/// [T-ios-js-dialogs-256] Presents real system dialogs for the page's
/// `alert()` / `confirm()` / `prompt()`.
///
/// Two rules govern every method here, because breaking either is worse than
/// the bug being fixed:
///
///  1. **The completion handler must be called exactly once.** WebKit traps on
///     a second call, and never calling it leaves the page's JS suspended
///     forever. Each handler is therefore wrapped in `DialogReply`, which
///     collapses repeat calls — a real hazard, since a UIAlertController can
///     be dismissed out from under us (sheet closing, scene backgrounding)
///     while its actions are still live.
///  2. **A dialog that cannot be presented must still answer.** If there is no
///     view controller to present from, we reply with the same default the
///     no-delegate behaviour used, rather than stranding the page.
extension WebViewHolder: WKUIDelegate {
    /// Single-shot wrapper around a WebKit completion handler.
    private final class DialogReply<T> {
        private let lock = NSLock()
        private var handler: ((T) -> Void)?
        init(_ handler: @escaping (T) -> Void) { self.handler = handler }
        func send(_ value: T) {
            lock.lock()
            let h = handler
            handler = nil
            lock.unlock()
            h?(value)
        }
    }

    /// The controller to present from: the one actually hosting this webview,
    /// walked up to its topmost presented descendant. Anchoring on the webview
    /// (rather than the key window's root) keeps the dialog attached to the
    /// preview that raised it, which matters while the preview is itself a
    /// sheet presented over the chat.
    private func dialogPresenter() -> UIViewController? {
        var responder: UIResponder? = webView
        var owner: UIViewController?
        while let r = responder {
            if let vc = r as? UIViewController { owner = vc; break }
            responder = r.next
        }
        if owner == nil {
            owner = UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }
                .first?.rootViewController
        }
        guard var top = owner else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    /// Dialog title: the page title when there is one, else the host. Mirrors
    /// what Safari shows, and tells the user which page is asking.
    private var dialogTitle: String {
        if !pageTitle.isEmpty { return pageTitle }
        if let host = webView?.url?.host, !host.isEmpty { return host }
        return ""
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        let reply = DialogReply<Void> { completionHandler() }
        guard let presenter = dialogPresenter() else { reply.send(()); return }

        let alert = UIAlertController(title: dialogTitle, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { _ in
            reply.send(())
        })
        presenter.present(alert, animated: true)
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        let reply = DialogReply<Bool>(completionHandler)
        guard let presenter = dialogPresenter() else { reply.send(false); return }

        let alert = UIAlertController(title: dialogTitle, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in
            reply.send(false)
        })
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { _ in
            reply.send(true)
        })
        presenter.present(alert, animated: true)
    }

    /// Keep target=_blank/window.open navigation in this same in-app preview.
    /// Returning nil without loading would silently leave users on the old page.
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard webView === self.webView, navigationAction.targetFrame == nil,
              let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "about", "minis"].contains(scheme) else {
            return nil
        }
        if url.scheme?.lowercased() == "minis" {
            let resources: Set<String> = ["workspace", "attachments", "offloads", "browser", "shared", "memory", "skills", "mounts"]
            guard let host = url.host?.lowercased(), resources.contains(host) else { return nil }
        }
        guard webView.window != nil else { return nil }
        var request = navigationAction.request
        request.url = ChatLinkURLNormalizer.normalize(url) ?? url
        WebKitContainerEnvironment.withRealContainerEnvironment { _ = webView.load(request) }
        return nil
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let reply = DialogReply<String?>(completionHandler)
        guard let presenter = dialogPresenter() else { reply.send(nil); return }

        let alert = UIAlertController(title: dialogTitle, message: prompt, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = defaultText
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in
            reply.send(nil)
        })
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { [weak alert] _ in
            // JS distinguishes "" (user confirmed an empty box) from nil
            // (cancelled), so an empty field must still come back as "".
            reply.send(alert?.textFields?.first?.text ?? "")
        })
        presenter.present(alert, animated: true)
    }
}

/// Stable admission boundary outside the WK view identity. Neither publication of
/// a failure nor a later foreground event counts as a request to retry it.
struct WebPreviewSurface: View {
    @ObservedObject var holder: WebViewHolder
    let immersive: Bool
    let arbitrateDismissal: Bool

    init(holder: WebViewHolder, immersive: Bool = false, arbitrateDismissal: Bool = false) {
        self.holder = holder
        self.immersive = immersive
        self.arbitrateDismissal = arbitrateDismissal
    }

    @ObservedObject private var fallback = BrowserSafariFallback.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSource = false
    @State private var safari: SafariBrowserView.Request?
    @State private var showLocalHTML = false

    var body: some View {
        ZStack {
            if let view = holder.webView {
                ReusableWebView(webView: view).id(holder.generation)
                    .background {
                        if arbitrateDismissal {
                            WebViewDismissArbiterGate(webView: view).id(holder.generation)
                                .frame(width: 0, height: 0)
                        }
                    }
                    .onAppear {
                        guard view === holder.webView else { return }
                        if immersive {
                            view.scrollView.contentInsetAdjustmentBehavior = .never
                            view.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
                        }
                        holder.startIfNeeded()
                    }
            }
            if let error = holder.loadError {
                if holder.webView == nil {
                    stopped(error)
                } else {
                    WebLoadErrorOverlay(error: error) { holder.retryFailedLoad() }
                }
            } else if holder.webView == nil || (holder.isLoading && !holder.hasCommittedContent) {
                WebLoadingOverlay()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { holder.prepare() }
        .onChange(of: fallback.probeRevision) { _ in holder.probeChanged() }
        .onChange(of: fallback.isActive) { active in
            if active && holder.webView != nil { holder.blockPreview() }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { holder.prepare() }
            else if holder.isChecking { fallback.backgrounded() }
        }
        .onDisappear { holder.releasePreview() }
        .sheet(isPresented: $showSource) { MinisTextPreviewView(fileURL: holder.originalURL) }
        .fullScreenCover(item: $safari) { request in
            SafariBrowserView(request: request).ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showLocalHTML) {
            LocalHTMLSafariPreview(fileURL: holder.originalURL)
        }
    }

    private func stopped(_ error: WebLoadError) -> some View {
        VStack(spacing: 14) {
            Text(error.title).font(.headline)
            Text(error.message).foregroundStyle(.secondary)
            if holder.localFile && holder.originalURL.isFileURL {
                if ["html", "htm"].contains(holder.originalURL.pathExtension.lowercased()) {
                    Button("兼容模式打开 HTML") { showLocalHTML = true }
                    Text("兼容预览会执行脚本，并临时只读提供此文件目录内的网页资源。请仅打开可信 HTML。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button("查看 HTML 源码（不运行脚本）") { showSource = true }
            } else if !holder.localFile, let request = SafariBrowserView.Request(holder.originalURL) {
                Button("在应用内 Safari 打开") { safari = request }
            }
            if !fallback.isActive {
                Button("重试") { holder.retryFailedLoad() }
            }
        }
        .multilineTextAlignment(.center).padding(28)
    }
}

/// Thin representable that places an existing WKWebView into SwiftUI without re-creating it.
struct ReusableWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - Sheet dismiss arbitration (gesture layer, synchronous)

/// [T-webview-preview-swipe-dismiss] Arbitrates the system sheet's
/// interactive-dismiss pan against the WKWebView's page content AT THE GESTURE
/// RECOGNITION LAYER — synchronously, in the same runloop, with no SwiftUI
/// round-trip.
///
/// The earlier approach flipped `.interactiveDismissDisabled` through a
/// `UILongPressGestureRecognizer → DispatchQueue.main.async → @State → SwiftUI
/// diff → UISheetPresentationController` chain. That chain adds ≥1–2 runloop
/// ticks of latency: on a FAST flick, the system dismiss pan crosses its
/// recognition threshold and `.began`s before the flag reaches the sheet, and
/// `interactiveDismissDisabled` cannot roll back an already-begun gesture — so
/// the preview dismissed mid-drag. Slow drags happened to work only because the
/// chain had time to settle first.
///
/// Instead: locate the sheet's dismiss pan and install ourselves as its
/// delegate (chaining the original so system behavior is untouched for the
/// cases we don't veto). In `gestureRecognizerShouldBegin(dismissPan)` we
/// synchronously return `false` when the touch is inside the web content — the
/// dismiss pan then fails to begin and the page owns the gesture. This decision
/// happens the instant UIKit evaluates the pan, so a flick can't outrun it.
///
/// A pull-down that STARTS on the nav bar (outside the web view) is left to the
/// original delegate → the sheet still dismisses there; the toolbar xmark and
/// the "…" menu Close are unaffected.
final class SheetDismissArbiter: NSObject, UIGestureRecognizerDelegate {
    private weak var webView: WKWebView?
    private weak var dismissPan: UIPanGestureRecognizer?
    private weak var originalDelegate: UIGestureRecognizerDelegate?
    private var retries = 0

    func attach(to webView: WKWebView) {
        self.webView = webView
        installIfPossible()
    }

    func detach() {
        // Restore the system's own delegate so a reused presentation isn't left
        // pointing at a torn-down arbiter.
        if let dismissPan, dismissPan.delegate === self {
            dismissPan.delegate = originalDelegate
        }
        dismissPan = nil
        originalDelegate = nil
        webView = nil
        retries = 0
    }

    /// The sheet's dismiss pan only exists once the presentation is on-window.
    /// Poll a few frames (like WebViewHolder.startIfNeeded) until it appears.
    private func installIfPossible() {
        guard dismissPan == nil, let webView else { return }
        if let pan = Self.findSheetDismissPan(from: webView) {
            originalDelegate = pan.delegate
            pan.delegate = self
            dismissPan = pan
            return
        }
        retries += 1
        if retries > 40 { return } // ~2s; give up quietly, .interactiveDismissDisabled fallback still armed
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.installIfPossible()
        }
    }

    /// Walk from the web view up to the window, collecting pan recognizers on
    /// ancestor views, and pick the one owned by the sheet presentation
    /// machinery. The dismiss pan lives on a presentation-container ancestor
    /// (not on the web view or its scrollView) and its delegate/target is a
    /// `UISheetPresentationController`-family object — identify by that class
    /// name so we never grab the web view's own scroll/zoom pans.
    private static func findSheetDismissPan(from webView: WKWebView) -> UIPanGestureRecognizer? {
        let scrollPan = webView.scrollView.panGestureRecognizer
        var node: UIView? = webView.superview
        while let view = node {
            let hostName = String(describing: type(of: view))
            for gr in view.gestureRecognizers ?? [] {
                guard let pan = gr as? UIPanGestureRecognizer, pan !== scrollPan else { continue }
                // Identify the sheet dismiss pan by its delegate class (a
                // UISheetPresentationController-family object), the recognizer's
                // own debug description (carries its target class names), or the
                // host view's class — all PUBLIC/safe reads, no fragile KVC.
                let delegateName = pan.delegate.map { String(describing: type(of: $0)) } ?? ""
                let panDesc = pan.description
                let looksSheet =
                    delegateName.contains("Sheet") || delegateName.contains("Dismiss")
                    || panDesc.contains("Sheet") || panDesc.contains("Dismiss")
                    || hostName.contains("Sheet") || hostName.contains("Dimming")
                if looksSheet { return pan }
            }
            node = view.superview
        }
        return nil
    }

    // MARK: UIGestureRecognizerDelegate (chained to originalDelegate)

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === dismissPan, let webView {
            // Synchronous veto: if the touch is inside the live web content,
            // the page owns this gesture — don't let the sheet dismiss begin.
            let loc = gestureRecognizer.location(in: webView)
            if webView.bounds.contains(loc) {
                return false
            }
        }
        // Anything else (or a touch outside the web content, e.g. the nav bar):
        // defer to the system's own decision.
        if let originalDelegate,
           originalDelegate.responds(to: #selector(UIGestureRecognizerDelegate.gestureRecognizerShouldBegin(_:))) {
            return originalDelegate.gestureRecognizerShouldBegin?(gestureRecognizer) ?? true
        }
        return true
    }

    // Forward the other delegate callbacks the system relies on, so chaining
    // our delegate in doesn't change the sheet pan's relationship with sibling
    // recognizers (scroll views etc.).
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        originalDelegate?.gestureRecognizer?(gestureRecognizer, shouldRecognizeSimultaneouslyWith: other) ?? false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        originalDelegate?.gestureRecognizer?(gestureRecognizer, shouldRequireFailureOf: other) ?? false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        originalDelegate?.gestureRecognizer?(gestureRecognizer, shouldBeRequiredToFailBy: other) ?? false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldReceive touch: UITouch) -> Bool {
        originalDelegate?.gestureRecognizer?(gestureRecognizer, shouldReceive: touch) ?? true
    }
}

/// Installs a `SheetDismissArbiter` on the shared WKWebView's sheet dismiss pan.
/// Zero-size overlay — purely a hook onto the presentation gesture layer.
struct WebViewDismissArbiterGate: UIViewRepresentable {
    let webView: WKWebView

    func makeCoordinator() -> SheetDismissArbiter { SheetDismissArbiter() }

    func makeUIView(context: Context) -> UIView {
        context.coordinator.attach(to: webView)
        return UIView(frame: .zero)
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.attach(to: webView)
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: SheetDismissArbiter) {
        coordinator.detach()
    }
}

// MARK: - Safari-style Full-Screen Web Preview

/// Pure immersive fullscreen preview — no chrome at all. The user enters
/// this from the sheet preview's "..." menu (Fullscreen) and exits by
/// swiping down from the top edge; the host swaps back to the sheet
/// preview via `onCollapse` so all the menu actions (share, reload,
/// desktop-mode, …) are reachable again.
struct MinisSafariView: View {
    @StateObject private var holder: WebViewHolder
    let shareURL: URL
    let isLocalFile: Bool
    let onCollapse: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearanceMode") private var appearanceMode: Int = 0

    @State private var showShareSheet: Bool = false

    init(url: URL, localFile: Bool, onCollapse: (() -> Void)? = nil) {
        _holder = StateObject(wrappedValue: WebViewHolder(url: url, localFile: localFile))
        self.shareURL = url
        self.isLocalFile = localFile
        self.onCollapse = onCollapse
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            WebPreviewSurface(holder: holder, immersive: true)
                .ignoresSafeArea()

            // Always-on floating "…" menu button in the bottom-right
            // corner. Doesn't toggle on accidental taps — the user has
            // to deliberately hit the 44pt target. Menu carries the
            // four immersive actions (exit fullscreen, reload, share,
            // close).
            menuButton
                .padding(.trailing, 18)
                .padding(.bottom, 18) // clears the home-indicator gutter
        }
        .statusBarHidden(true)
        .minisHidePersistentSystemOverlays()
        .preferredColorScheme(appearanceMode == 1 ? .light : appearanceMode == 2 ? .dark : nil)
        .sheet(isPresented: $showShareSheet) {
            MinisShareSheet(url: shareURL)
        }
    }

    @ViewBuilder
    private var menuButton: some View {
        Menu {
            // Exit fullscreen — only meaningful when there's a sheet
            // to return to. In standalone presentations this would
            // duplicate Close, so we omit it.
            if onCollapse != nil {
                Button {
                    exitFullscreen(returnToSheet: true)
                } label: {
                    Label(AppLocalized("Exit Fullscreen"), systemImage: "arrow.down.right.and.arrow.up.left")
                }
            }
            Button {
                reload()
            } label: {
                Label(AppLocalized("Reload"), systemImage: "arrow.clockwise")
            }
            Button {
                holder.printPage()
            } label: {
                Label(AppLocalized("Print"), systemImage: "printer")
            }
            Button {
                showShareSheet = true
            } label: {
                Label(AppLocalized("Share"), systemImage: "square.and.arrow.up")
            }
            Divider()
            Button(role: .destructive) {
                exitFullscreen(returnToSheet: false)
            } label: {
                Label(AppLocalized("Close"), systemImage: "xmark")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(
                    Circle()
                        .fill(.ultraThinMaterial)
                )
                .overlay(
                    Circle()
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
        }
        .accessibilityLabel("More")
    }

    private func reload() { holder.reload() }

    private func exitFullscreen(returnToSheet: Bool) {
        if returnToSheet, let onCollapse {
            onCollapse()
        } else {
            dismiss()
        }
    }
}

// MARK: - Sheet Link Preview

struct MinisLinkPreviewView: View {
    let url: URL
    let browserPool: BrowserTabPool?
    var onExpand: ((WebViewHolder) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearanceMode") private var appearanceMode: Int = 0
    @StateObject private var holder: WebViewHolder
    @State private var showShareSheet = false
    @State private var desktopMode: Bool = false

    init(url: URL, browserPool: BrowserTabPool?, onExpand: ((WebViewHolder) -> Void)? = nil) {
        self.url = url
        self.browserPool = browserPool
        self.onExpand = onExpand
        _holder = StateObject(wrappedValue: WebViewHolder(url: url, localFile: false))
    }

    var body: some View {
        MinisNavigationStack {
            WebPreviewSurface(holder: holder, arbitrateDismissal: true)
                // Only ignore the keyboard inset — keeping the top safe area
                // so the MinisNavigationStack's navigation bar reliably pushes
                // page content down instead of floating over it. Used to be
                // `.ignoresSafeArea()`: inside a `.sheet` that happened to
                // work because the sheet chrome provided the inset anyway,
                // but inside a `.fullScreenCover` (see ToolLiveSheet's
                // `$linkPreviewURL` path) the full-screen hosting controller
                // laid the web view out under the toolbar, so the ChatGPT
                // header etc. ended up hidden behind our own toolbar.
                .ignoresSafeArea(.keyboard)
                .navigationTitle(holder.pageTitle.isEmpty ? (url.host ?? url.absoluteString) : holder.pageTitle)
                .navigationBarTitleDisplayMode(.inline)
                .minisToolbarBackground(.ultraThinMaterial, for: .navigationBar)
                .minisToolbarBackground(.visible, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        WebPreviewMoreMenu(
                            url: url,
                            holder: holder,
                            allowOpenInSafari: true,
                            desktopMode: $desktopMode,
                            showShareSheet: $showShareSheet,
                            onExpand: { onExpand?(holder) }
                        )
                    }
                }
        }
        .minisPresentationDetents([.large])
        // [T-ios-html-preview-wide-sheet] Widen to a page-style sheet on
        // iPad/Mac, reusing the shared modifier from AIChatView.swift. iPhone
        // unaffected (presentationSizing is iOS18+ and .page only affects
        // iPad/Mac form sheets).
        .modifier(WideSheetSizingModifier())
        .minisPresentationDragIndicator(.hidden)
        // [T-webview-preview-swipe-dismiss] Interactive-dismiss arbitration is
        // now done at the gesture layer by WebViewDismissArbiterGate (above),
        // which vetoes the sheet dismiss pan synchronously when the touch is on
        // page content — fast flicks included. No `.interactiveDismissDisabled`
        // binding here: that SwiftUI round-trip was too slow to catch a flick,
        // and leaving dismiss enabled preserves nav-bar pull-down + xmark.
        .preferredColorScheme(appearanceMode == 1 ? .light : appearanceMode == 2 ? .dark : nil)
        .sheet(isPresented: $showShareSheet) {
            MinisShareSheet(url: url)
        }
    }
}
