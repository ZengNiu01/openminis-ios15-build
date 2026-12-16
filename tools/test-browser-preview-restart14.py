#!/usr/bin/env python3
"""In-chat web preview must survive a WebContent process death.

Source contracts only (Linux host): no Swift execution, Xcode build or device run.
"""
from pathlib import Path
import unittest

R = Path(__file__).resolve().parents[1]
SHEET = (R / "src/ios/Views/Chat/WebPreviewSheet.swift").read_text()


class PreviewRestart(unittest.TestCase):
    def test_webview_is_replaceable_and_published(self):
        holder = SHEET.split("final class WebViewHolder", 1)[1].split("    /// Start the deferred navigation", 1)[0]
        self.assertIn("private(set) var webView: WKWebView", holder)
        self.assertIn("@Published private(set) var generation = 0", holder)
        self.assertNotIn("    let webView: WKWebView", holder)

    def test_one_configuration_factory_for_both_paths(self):
        self.assertIn("private static func makeConfiguration(localFile: Bool) -> WKWebViewConfiguration", SHEET)
        self.assertIn("let config = Self.makeConfiguration(localFile: localFile)", SHEET)
        self.assertIn("let config = Self.makeConfiguration(localFile: pendingLocalFile)", SHEET)
        factory = SHEET.split("private static func makeConfiguration", 1)[1].split("/// One wiring path", 1)[0]
        self.assertIn("config.processPool = BrowserUseManager.sharedProcessPool", factory)
        self.assertIn("config.websiteDataStore = .default()", factory)
        self.assertIn("sharedMinisSchemeHandler", factory)
        self.assertIn("return config", factory)

    def test_rebuild_replaces_instance_and_keeps_cookie_store(self):
        body = SHEET.split("func replaceTerminatedWebView(lastURL: URL?)", 1)[1].split("/// Start the deferred navigation", 1)[0]
        self.assertIn("webView = view", body)
        self.assertIn("wire(view, localFile: pendingLocalFile)", body)
        self.assertIn("observations.forEach { $0.invalidate() }", body)
        self.assertIn("webView.navigationDelegate = nil", body)
        self.assertIn("didStart = false", body)
        self.assertIn("generation &+= 1", body)
        # No second data store: cookies/localStorage must survive the rebuild.
        self.assertNotIn("WKWebsiteDataStore(", body)

    def test_termination_rebuilds_before_offering_retry(self):
        term = SHEET.split("func webViewWebContentProcessDidTerminate(_ webView: WKWebView)", 1)[1].split("// [T-ios-webview-error-ui] Surface load failures", 1)[0]
        self.assertIn("guard webView === self.webView else { return }", term)
        self.assertLess(term.index("replaceTerminatedWebView(lastURL:"), term.index("loadError = WebLoadError("))
        self.assertIn("failedURL: pendingURL", term)

    def test_hosting_views_recreate_on_generation(self):
        self.assertEqual(SHEET.count("ReusableWebView(webView: holder.webView).id(holder.generation)"), 2)
        self.assertIn("WebViewDismissArbiterGate(webView: holder.webView).id(holder.generation)", SHEET)

    def test_wiring_targets_the_given_view(self):
        wire = SHEET.split("private func wire(_ view: WKWebView, localFile: Bool)", 1)[1].split("/// WebKit reported", 1)[0]
        self.assertIn("view.navigationDelegate = self", wire)
        self.assertIn("view.uiDelegate = self", wire)
        self.assertIn("view.configuration.userContentController.add(", wire)
        self.assertIn("view.customUserAgent = ua", wire)
        self.assertNotIn("webView.customUserAgent = ua", wire)
        self.assertIn("observations = [", wire)

    def test_scheme_handoff_stays_restricted(self):
        policy = SHEET.split("decidePolicyFor navigationAction", 1)[1].split("func webViewWebContentProcessDidTerminate", 1)[0]
        self.assertIn('["http", "https", "about", "blob", "file"].contains(scheme)', policy)
        self.assertIn('["mailto", "tel", "sms", "maps"].contains(scheme)', policy)
        self.assertIn("navigationAction.navigationType == .linkActivated", policy)


if __name__ == "__main__":
    unittest.main(verbosity=2)
