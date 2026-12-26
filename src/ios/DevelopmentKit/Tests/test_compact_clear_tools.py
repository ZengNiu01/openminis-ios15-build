"""压缩成功后清空工具计数，设置页不再提示新会话续接。"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[4]
METRICS = (ROOT / 'src/ios/DevelopmentKit/ChatRunStatusMetrics.swift').read_text(encoding='utf-8')
COMP = (ROOT / 'src/ios/Agent/Chat/AIChatViewModel+Compaction.swift').read_text(encoding='utf-8')
TOOL = (ROOT / 'src/ios/Agent/Chat/AIChatViewModel+ToolCountCompaction.swift').read_text(encoding='utf-8')
YAML = (ROOT / 'codemagic.yaml').read_text(encoding='utf-8')


class ClearToolCountsTests(unittest.TestCase):
    def test_metrics_can_reset_tool_counts(self):
        self.assertIn('mutating func resetToolCounts(baseline: Set<UUID>)', METRICS)
        self.assertIn('knownTools.removeAll()', METRICS)
        self.assertIn('baselineToolIDs = baseline', METRICS)

    def test_vm_clears_counts_after_a_committed_compaction(self):
        self.assertIn('func clearRunToolCounts()', TOOL)
        self.assertIn('chatRunMetrics.resetToolCounts(baseline: ids)', TOOL)
        marker = 'compactProgressCommitted = true'
        tail = COMP[COMP.index(marker):COMP.index(marker) + 400]
        self.assertIn('clearRunToolCounts()', tail)

    def test_no_new_session_hint_in_settings(self):
        self.assertNotIn('仍需新会话续接', TOOL)
        self.assertNotIn('仍需新会话续接', COMP)

    def test_version_bumped(self):
        self.assertRegex(YAML, r'CLOUD_PACKAGE_VERSION: "1\.15\.\d+"')


if __name__ == '__main__':
    unittest.main()
