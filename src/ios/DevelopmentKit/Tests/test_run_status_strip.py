"""Run the status strip's actual Swift sizing policy; check its iOS 15 wiring."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SOURCE = (Path(__file__).resolve().parents[1] / 'ChatRunStatusStrip.swift').read_text()


class RunStripTests(unittest.TestCase):
    def test_full_row_remains_the_only_measurement(self):
        fit = SOURCE.split('private func fittedRow(')[1].split('private func stripRow(')[0]
        probe, visible = fit.split('.overlayPreferenceValue(')
        self.assertIn('compact: false', probe.split('} else {')[1])
        self.assertIn('.fixedSize(horizontal: true, vertical: false)', probe)
        self.assertIn('value: proxy.size.width', probe)
        self.assertIn('.allowsHitTesting(false)', probe)
        self.assertIn('.accessibilityHidden(true)', probe)
        self.assertIn('layout.needsCompactRow(idealWidth: idealWidth)', visible)
        self.assertNotIn('geometry.size.width < 340', SOURCE)
        self.assertNotIn('ViewThatFits(', SOURCE)

    def test_counter_and_context_ring_share_decision_not_metrics(self):
        self.assertIn('counter(snapshot, compact: compact)', SOURCE)
        self.assertIn('rings(snapshot, compact: compact, tight: tight)', SOURCE)
        self.assertIn('if !compact { ring(snapshot.contextFraction', SOURCE)
        self.assertIn('if !tight && toolRingVisible(snapshot)', SOURCE)
        self.assertIn('RunStripLayout.counterSize(compact: compact, tall: tall)', SOURCE)
        self.assertIn(r'Text("\(snapshot.completedTools)/\(snapshot.totalTools)")', SOURCE)
        self.assertIn('percentage(snapshot.contextFraction)', SOURCE)
        self.assertEqual(SOURCE.count('let snapshot = state\n'), 1)

    def test_badge_preserves_real_input_and_scheduled_jobs(self):
        ios = Path(__file__).resolve().parents[2]
        source = (ios / 'Agent/Chat/AIChatViewModel+Misc.swift').read_text()
        tag = source.index('if deferUntilIdle, let report = chatMsg.agentCallback, report.kind != .scheduled')
        mark = source.index('prompt.subagentReport = (report.kind, report.jobId)', tag)
        self.assertLess(mark, source.index('promptQueue.append(prompt)'))
        self.assertIn('if snapshot.queuedPrompts > 0', SOURCE)

    def test_badge_ignores_results_and_stale_progress_without_draining(self):
        source = (Path(__file__).resolve().parents[1] / 'ChatRunStatusMetrics.swift').read_text()
        self.assertIn('queuedPrompts: pendingStripPromptCount(sessionID: sid)', source)
        code = source.split('private func pendingStripPromptCount(', 1)[1].split('return count', 1)[0]
        for clause in ('for prompt in promptQueue', 'if let report = prompt.subagentReport',
                       'guard report.kind == .progress', 'job(id: report.jobID)',
                       'job.target.parentSessionId == sessionID',
                       'job.state == .running || job.state == .pending else { continue }'):
            self.assertIn(clause, code)
        self.assertNotIn('promptQueue.', code)
        self.assertNotIn('AgentCallback.parse', code)

    def test_swift_layout(self):
        frontend = os.environ.get('SWIFT_FRONTEND')
        swift = [frontend, '-interpret'] if frontend else [shutil.which('swift')]
        if not swift[0]:
            self.skipTest('install Swift or specify SWIFT_FRONTEND')
        start = SOURCE.index('private struct RunStripLayout {')
        end = SOURCE.index('private struct RunStripIdealWidthKey:')
        test = 'import Foundation\n' + SOURCE[start:end] + '''
func verify() {
    let phone = RunStripLayout(availableWidth: 366)
    let widths: [CGFloat] = [312, 390, 391, 443, 390, 312]
    precondition(widths.map { phone.needsCompactRow(idealWidth: $0) } ==
                 [false, false, true, true, false, false])
    precondition(!RunStripLayout(availableWidth: 500).needsCompactRow(idealWidth: 443))
    precondition(RunStripLayout(availableWidth: 980).needsCompactRow(idealWidth: 761))
    precondition(!RunStripLayout(availableWidth: 296).needsCompactRow(idealWidth: 301))
    precondition(RunStripLayout(availableWidth: 210).needsCompactRow(idealWidth: 350))
    for w in 0...1024 {
        let row = RunStripLayout(availableWidth: CGFloat(w))
        precondition(row.rowWidth * row.scale <= CGFloat(w) + 0.0001)
        precondition(row.tight == (w < 300))
        if (242...390).contains(w) { precondition(row.rowWidth == 390) }
    }
    for tall in [true, false] {
        let small = RunStripLayout.counterSize(compact: true, tall: tall)
        let normal = RunStripLayout.counterSize(compact: false, tall: tall)
        precondition(small >= 9 && small < normal)
    }
}
verify()
'''
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'RunStripLayoutTests.swift'
            path.write_text(test)
            subprocess.run([*swift, str(path)], check=True, timeout=45)


if __name__ == '__main__':
    unittest.main()
