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

    def test_only_terminal_blocks_retire_on_verified_seamless_commit(self):
        committed = COMP.index('compactProgressCommitted = true')
        self.assertLess(COMP.index('persistedMarker.summary == marker.summary'), committed)
        tail = COMP[committed:COMP.index('self.cachedLatestMarker = marker', committed)]
        self.assertIn('if seamless {', tail)
        self.assertNotIn('Task.isCancelled', tail)
        self.assertLess(COMP.index('if seamless && Task.isCancelled'), COMP.index('await ChatStore.shared.insertCompactMarker(marker)'))
        self.assertIn('frozenToolCounts = pending ? nil', METRICS)
        loop = (ROOT / 'src/ios/Agent/Chat/AIChatViewModel+AgentLoop.swift').read_text()
        self.assertEqual(loop.count('chatRunMetrics.forgetDiscardedTools(discarded)'), 3)
        self.assertEqual(COMP.count('commitSeamlessToolCutoff('), 1)
        self.assertIn('chatRunMetrics.commitSeamlessToolCutoff(preview)', tail)
        code = METRICS.split('mutating func commitSeamlessToolCutoff', 1)[1].split('mutating func retireCompletedPreview', 1)[0]
        done, live = code.split('case .running?, .streaming?:')
        for word in ['.success?', '.failed?', '.cancelled?', 'baselineToolIDs.insert(id)', 'knownTools.removeValue', 'clearedPreviewIDs.insert(id)']:
            self.assertIn(word, done)
        self.assertIn('carriedPreviewIDs.insert(id)', live)
        self.assertIn('frozenToolCounts = nil', live)
        self.assertNotIn('baselineToolIDs.insert', live)
        self.assertNotIn('block.toolStatus =', code)
        self.assertIn('chatRunMetrics.showsPreview(block.id, inHistory: message.isCompactedHistory)', TOOL)

    def test_preview_reset_requires_verified_commit(self):
        ui = (ROOT/'src/ios/Views/Chat/AIChatView/AIChatView+MessagesArea.swift').read_text()
        self.assertIn('.id(vm.toolPreviewGeneration)', ui)
        commit = COMP.index('compactProgressCommitted = true')
        self.assertNotIn('toolPreviewGeneration =', COMP[:commit])
        self.assertLess(COMP.index('persistedMarker.lastCompactedMessageId == marker.lastCompactedMessageId'), commit)
        self.assertLess(COMP.index('chatRunMetrics.commitSeamlessToolCutoff(preview)'), COMP.index('toolPreviewGeneration = UUID()'))
        self.assertIn('chatRunMetrics.retireCompletedPreview(visible)',COMP[commit:])
        body = METRICS.split('mutating func retireCompletedPreview',1)[1].split('mutating func forgetDiscardedTools',1)[0]
        terminal, pending = body.split('case .running?, .streaming?:')
        self.assertIn('clearedPreviewIDs.insert(block.id)',terminal)
        self.assertNotIn('clearedPreviewIDs.insert', pending)
        self.assertIn('carriedPreviewIDs.insert(block.id)',pending)

    def test_seamless_divider_scoped_to_original_batch(self):
        helper=COMP.split('func applyPendingSeamlessDivider()',1)[1].split('func compactAll()',1)[0]
        for token in ['sessionId == pending.session', 'marker.id == pending.marker', 'marker.sessionId == pending.session', 'rows.insert(divider, at: anchor + 1)', 'divider.compactSummary = marker.summary', 'messages.filter { $0.role != .compactDivider }']:
            self.assertIn(token, helper)
        self.assertIn('if !isProcessing { applyPendingSeamlessDivider() }', COMP)
        self.assertIn('messages[...upper] where !row.isQueued', COMP)
        self.assertIn('let split = streamingRow == anchor',TOOL)
        self.assertIn('return split && seamlessCompactionScheduled',TOOL)
        vm=(ROOT/'src/ios/Agent/Chat/AIChatViewModel.swift').read_text()
        self.assertIn('applyPendingSeamlessDivider()',vm.split('else if !isProcessing && oldValue {',1)[1][:160])

    def test_no_new_session_hint_in_settings(self):
        self.assertNotIn('仍需新会话续接', TOOL)
        self.assertNotIn('仍需新会话续接', COMP)

    def test_version_bumped(self):
        self.assertRegex(YAML, r'CLOUD_PACKAGE_VERSION: "1\.15\.\d+"')


if __name__ == '__main__':
    unittest.main()
