"""无感压缩：后台不强制切默认；临时失败保持无感，其他失败按会话降级。"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[4]
COMP = (ROOT / 'src/ios/Agent/Chat/AIChatViewModel+ToolCountCompaction.swift').read_text(encoding='utf-8')
MODE = (ROOT / 'src/ios/Agent/Chat/ToolCountAutomationMode.swift').read_text(encoding='utf-8')
COMPACT_ALL = (ROOT / 'src/ios/Agent/Chat/AIChatViewModel+Compaction.swift').read_text(encoding='utf-8')
YAML = (ROOT / 'codemagic.yaml').read_text(encoding='utf-8')


class SeamlessBackgroundTests(unittest.TestCase):
    def setUp(self):
        start = COMP.index('func compactToolCountBoundaryIfNeeded()')
        self.gate = COMP[start:start + 3200]

    def test_background_no_longer_forces_blocking_compaction(self):
        self.assertNotIn('UIApplication.shared.applicationState == .active', self.gate)
        self.assertIn('ToolCountAutomationMode.seamless(scope: projectSettingsScope),', self.gate)
        self.assertIn('!ToolCountAutomationMode.seamlessFallback(scope: automationScope)', self.gate)

    def test_nontransient_failure_switches_to_default_instead_of_pausing(self):
        start = COMP.index('func startSeamlessCompaction(')
        body = COMP[start:COMP.index('func clearRunToolCounts()', start)]
        self.assertIn('ToolCountAutomationMode.setSeamlessFallback(true, scope: self.automationScope)', body)
        self.assertIn('self.toolCountAutomaticCompactionSuppressed = false', body)
        self.assertIn('已切换为默认压缩方式', body)
        self.assertNotIn('已暂停本会话的自动压缩', body)
        self.assertNotIn('pushFront(.paused', body)

    def test_success_clears_fallback_and_settings_reset_it(self):
        start = COMP.index('func startSeamlessCompaction(')
        body = COMP[start:COMP.index('func clearRunToolCounts()', start)]
        self.assertIn('ToolCountAutomationMode.setSeamlessFallback(false, scope: self.automationScope)', body)
        set_mode = COMP[COMP.index('func setToolAutomationMode('):]
        self.assertIn('ToolCountAutomationMode.setSeamlessFallback(false, scope: automationScope)', set_mode[:900])

    def test_fallback_is_per_scope_and_cleared_when_seamless_turned_on(self):
        self.assertIn('static func seamlessFallbackKey(scope: String) -> String', MODE)
        self.assertIn('"toolAutomation.seamlessFallback.\\(scope)"', MODE)
        self.assertIn('static func seamlessFallback(scope: String) -> Bool', MODE)
        self.assertIn('static func setSeamlessFallback(_ value: Bool, scope: String)', MODE)
        body = MODE[MODE.index('static func setSeamless('):]
        self.assertIn('if value { setSeamlessFallback(false, scope: sessionScope) }', body[:400])

    def test_manual_compaction_also_uses_seamless(self):
        body = COMPACT_ALL[COMPACT_ALL.index('func compactAll()'):]
        body = body[:body.index('static let syntheticUserTextPrefixes')]
        self.assertIn('ToolCountAutomationMode.seamless(scope: projectSettingsScope)', body)
        self.assertIn('!ToolCountAutomationMode.seamlessFallback(scope: automationScope)', body)
        self.assertIn('startSeamlessCompaction(anchor: lastActive.id, batch: batch)', body)
        # 无感分支必须在阻塞分支之前 return
        self.assertLess(body.index('startSeamlessCompaction'), body.index('await compactBefore(lastActive.id, batch: batch)'))

    def test_version_bumped(self):
        self.assertRegex(YAML, r'CLOUD_PACKAGE_VERSION: "1\.15\.\d+"')


if __name__ == '__main__':
    unittest.main()
