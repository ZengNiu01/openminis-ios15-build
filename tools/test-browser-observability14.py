from pathlib import Path
import unittest
from tree_sitter import Language, Parser
import tree_sitter_swift

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / "src/ios"


def parse(path):
    parser = Parser(Language(tree_sitter_swift.language()))
    return parser.parse(path.read_bytes()).root_node


class BrowserObservability14Tests(unittest.TestCase):
    def test_changed_swift_files_parse(self):
        paths = [IOS / "Diagnostics/BrowserResourceMonitor.swift"] + [
            IOS / "Agent/BrowserUse" / n for n in
            ("BrowserTabPool.swift", "BrowserSheetView.swift")]
        for path in paths:
            root = parse(path)
            # Match the repository's process-restart contract: reject root-level
            # ERROR nodes. The current tree-sitter-swift grammar flags existing
            # nested interpolation/closure syntax in BrowserResourceMonitor.
            errors = [n for n in root.children if n.type == "ERROR"]
            self.assertFalse(errors, str(path))

    def test_sheet_probes_current_live_view_repeatedly(self):
        source = (IOS / "Agent/BrowserUse/BrowserSheetView.swift").read_text()
        self.assertIn(".task(id: pool.selectedTabId)", source)
        self.assertIn("view.url != nil", source)
        self.assertIn("recordSheetLivenessProbe", source)
        self.assertIn("10_000_000_000", source)

    def test_probe_does_not_confuse_pool_local_tab_ids(self):
        source = (IOS / "Agent/BrowserUse/BrowserTabPool.swift").read_text()
        self.assertIn("guard matches.count == 1", source)
        self.assertIn("liveness-probe-ambiguous", source)

    def test_blank_probe_is_persisted_as_weak_not_terminal_evidence(self):
        monitor = (IOS / "Diagnostics/BrowserResourceMonitor.swift").read_text()
        self.assertIn('event=page-state-blank-probe', monitor)
        self.assertIn('interpretation=weak_signal_not_proof', monitor)
        self.assertIn('lastBlankProbeAt', monitor)
        self.assertIn('now.timeIntervalSince(previous) < 60', monitor)

    def test_termination_rotates_process_pool_but_preserves_data_store(self):
        manager = (IOS / "Agent/BrowserUse/BrowserUseManager.swift").read_text()
        block = manager.split('nonisolated func webViewWebContentProcessDidTerminate', 1)[1].split('// MARK: - WKDownloadDelegate', 1)[0]
        self.assertIn('self.processPool = WKProcessPool()', block)
        self.assertIn('replaceWebView', block)
        replacement = manager.split('private func replaceWebView', 1)[1].split('/// Restore the offscreen webView', 1)[0]
        self.assertIn('websiteDataStore: websiteDataStore', replacement)
        self.assertIn('autoLoad: false', block)

    def test_persistent_log_is_read_by_crash_diagnostics(self):
        monitor = (IOS / "Diagnostics/BrowserResourceMonitor.swift").read_text()
        diagnostics = (IOS / "Views/Settings/CrashDiagnosticsView.swift").read_text()
        self.assertIn("Logs/BrowserDiagnostics", monitor)
        self.assertIn("BrowserDiagnostics/webcontent-terminations.log", diagnostics)
        self.assertIn("case .browser", diagnostics)
        self.assertIn("CrashDiagnosticsExport.writeBundle", diagnostics)

    def test_diagnostic_does_not_claim_cause_or_private_metrics(self):
        monitor = (IOS / "Diagnostics/BrowserResourceMonitor.swift").read_text()
        self.assertIn("does NOT reveal why", monitor)
        self.assertIn("neither its pid nor its memory footprint", monitor)
        self.assertIn("webcontent_memory=unavailable_via_public_api", monitor)


if __name__ == "__main__":
    unittest.main(verbosity=2)
