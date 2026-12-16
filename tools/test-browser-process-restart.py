from pathlib import Path
import unittest
from tree_sitter import Language, Parser
import tree_sitter_swift

ROOT = Path(__file__).resolve().parents[1]
BROWSER = ROOT / "src/ios/Agent/BrowserUse"


def parse_swift(path):
    parser = Parser(Language(tree_sitter_swift.language()))
    tree = parser.parse(path.read_bytes())
    errors = [n for n in tree.root_node.children if n.type == "ERROR"]
    return tree, errors


class BrowserProcessRestartContractTests(unittest.TestCase):
    def test_swift_sources_parse_without_root_errors(self):
        for name in ("BrowserWebView.swift", "BrowserUseManager.swift", "BrowserTabPool.swift"):
            _, errors = parse_swift(BROWSER / name)
            self.assertFalse(errors, name)

    def test_webview_is_replaceable_without_tab_identity_change(self):
        view = (BROWSER / "BrowserWebView.swift").read_text()
        manager = (BROWSER / "BrowserUseManager.swift").read_text()
        self.assertIn("BrowserWebViewContainer", view)
        self.assertIn("uiView.setWebView(manager.webView)", view)
        self.assertIn("@Published private(set) var webViewGeneration", manager)
        self.assertIn("private func replaceWebView", manager)
        self.assertIn("oldView.navigationDelegate = nil", manager)
        self.assertIn("webViewGeneration &+= 1", manager)

    def test_process_death_preserves_session_and_does_not_loop(self):
        s = (BROWSER / "BrowserUseManager.swift").read_text()
        block = s.split("nonisolated func webViewWebContentProcessDidTerminate", 1)[1].split("// MARK: - WKDownloadDelegate", 1)[0]
        self.assertIn("guard webView === self.webView", block)
        self.assertIn("self.replaceWebView", block)
        self.assertIn("autoLoad: false", block)
        self.assertIn("configuration.websiteDataStore", s)
        self.assertIn("processPool: processPool", s)
        self.assertIn("websiteDataStore: websiteDataStore", s)

    def test_retry_uses_failed_url_and_does_not_reload_dead_object_only(self):
        s = (BROWSER / "BrowserUseManager.swift").read_text()
        retry = s.split("func retryFailedLoad()", 1)[1].split("// MARK: - JS Evaluation Helper", 1)[0]
        self.assertIn("lastRequestedURL ?? webView.url ?? URL(string: currentURL)", retry)
        self.assertIn("webView.load(URLRequest(url: url", retry)
        self.assertIn("var recoveryURL: URL?", s)

    def test_late_callbacks_are_identity_guarded(self):
        s = (BROWSER / "BrowserUseManager.swift").read_text()
        for marker in ("didFinish navigation", "didFail navigation", "didFailProvisionalNavigation"):
            block = s.split(marker, 1)[1].split("nonisolated func", 1)[0]
            self.assertIn("guard webView === self.webView", block)


if __name__ == "__main__":
    unittest.main(verbosity=2)
