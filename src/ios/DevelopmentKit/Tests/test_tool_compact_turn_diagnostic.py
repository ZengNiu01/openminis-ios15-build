"""轮次诊断：本段、会话累计与未计入轮次的口径必须一致。"""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[4]
SHEET = (ROOT / 'src/ios/Agent/Chat/AIChatViewModel+ToolCountCompaction.swift').read_text(encoding='utf-8')


class TurnDiagnosticTests(unittest.TestCase):
    def test_one_rule_governs_count_and_skipped(self):
        self.assertIn('static func counts(_ entry: AgentMessage) -> Bool {', SHEET)
        self.assertIn('return history[start...].filter(counts).count', SHEET)
        self.assertIn('return history[start...].filter { $0.role == .assistant && !counts($0) }.count', SHEET)

    def test_cumulative_ignores_the_marker(self):
        self.assertIn('var cumulativeReplyTurnCount: Int? {\n        CompactTurnWindow.count(in: agentHistory, after: nil)\n    }', SHEET)

    def test_threshold_still_uses_the_segment_count(self):
        self.assertIn('let turns = modelReplyTurnCount', SHEET)
        self.assertIn('let turnThresholdHit = threshold.map { (turns ?? 0) >= $0 } ?? false', SHEET)

    def test_settings_page_explains_the_gap(self):
        self.assertIn('会话累计 \\(cumulative) 轮', SHEET)
        self.assertIn('另有 \\(skipped) 轮未计入', SHEET)
        self.assertIn('会话累计已到服务端 \\(ToolCountAutomationMode.codexServerTurnLimit) 轮上限', SHEET)


if __name__ == '__main__':
    unittest.main()
