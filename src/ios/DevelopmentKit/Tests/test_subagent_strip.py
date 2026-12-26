"""子代理任务在原生状态条上的圆环。"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[4]
STRIP = (ROOT / 'src/ios/DevelopmentKit/ChatRunStatusStrip.swift').read_text(encoding='utf-8')
YAML = (ROOT / 'codemagic.yaml').read_text(encoding='utf-8')


class SubAgentStripTests(unittest.TestCase):
    def test_strip_observes_the_job_registry(self):
        self.assertIn('@ObservedObject private var jobRegistry = AgentJobRegistry.shared', STRIP)

    def test_counts_only_running_child_jobs_of_this_session(self):
        body = STRIP[STRIP.index('private var subAgentRunCount'):]
        body = body[:body.index('private func subAgentRings')]
        self.assertIn('guard let sid = vm.sessionId else { return 0 }', body)
        self.assertIn('$0.target.parentSessionId == sid && $0.state == .running', body)

    def test_rings_are_drawn_next_to_the_label(self):
        self.assertIn('if subAgentRunCount > 0 { subAgentRings(subAgentRunCount) }', STRIP)
        self.assertIn('Text("子代理任务")', STRIP)
        self.assertIn('spinningRing(color: .purple, title: "子代理任务运行中")', STRIP)

    def test_finished_jobs_leave(self):
        # 只按 .running 过滤，任务完成/失败后计数归零，圆环自然消失。
        self.assertNotIn('case done', STRIP)
        self.assertIn('$0.state == .running', STRIP)

    def test_version_bumped(self):
        self.assertRegex(YAML, r'CLOUD_PACKAGE_VERSION: "1\.15\.\d+"')


if __name__ == '__main__':
    unittest.main()
