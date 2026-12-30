"""90-tool compaction boundary model + Swift wiring; not Swift execution."""
from pathlib import Path
import unittest
R=Path(__file__).resolve().parents[4]/'src/ios'
def due(enabled,count,manual=False,busy=False):return not busy and (manual or enabled and count>=90)
class Compaction(unittest.TestCase):
 def test_off_never_triggers(self):self.assertFalse(due(False,92))
 def test_before_threshold(self):self.assertFalse(due(True,89))
 def test_at_threshold(self):self.assertTrue(due(True,90))
 def test_batch_overshoot(self):
  count=89
  for _ in range(3):count+=1
  self.assertEqual(count,92);self.assertTrue(due(True,count))
 def test_manual_independent(self):self.assertTrue(due(False,12,True))
 def test_non_reentrant(self):self.assertFalse(due(True,92,True,True))
 def test_after_success_counter_rearms(self):self.assertFalse(due(True,0))
 def test_preview_filter_is_not_the_reply_threshold(self):
  s=(R/'Agent/Chat/AIChatViewModel+ToolCountCompaction.swift').read_text()
  for x in ['message.role == .assistant','block.toolStatus != nil','chatRunMetrics.showsPreview(block.id, inHistory: message.isCompactedHistory)','CompactTurnWindow.count(in: agentHistory, after: cachedLatestMarker)','let turns = modelReplyTurnCount','turnThresholdHit']:self.assertIn(x,s)
  self.assertNotIn('activeToolPreviewCount',s.split('func compactToolCountBoundaryIfNeeded()')[1].split('@MainActor struct')[0])
 def test_no_task_cancel_or_duplicate_send(self):
  s=(R/'Agent/Chat/AIChatViewModel+ToolCountCompaction.swift').read_text()
  self.assertNotIn('currentTask.cancel',s);self.assertNotIn('send()',s)
  self.assertIn('cachedLatestMarker?.id != before',s)
  self.assertIn('allowDuringProcessing: true',s)
 def test_safe_boundary_before_next_request(self):
  s=(R/'Agent/Chat/AIChatViewModel+AgentLoop.swift').read_text()
  start=s.index('let shouldSplitRow = try await compactToolCountBoundaryIfNeeded(streamingRow: runMsgId)')
  end=s.index('// Trim old images:')
  self.assertLess(start,end)
  segment=s[start:end]
  self.assertIn('if shouldSplitRow {',segment)
  self.assertIn('runMsgId = fresh.id',segment)
  self.assertIn('self.committedBlockCount = 0',segment)
  self.assertLess(s.index('applyPendingSeamlessDivider()'),s.index('if msgIdx < 0 || msgIdx >= messages.count || messages[msgIdx].id != runMsgId'))
  self.assertIn('turnCount -= 1 // compaction itself',s)
  self.assertIn('self.prevCommittedBlockCount = 0',s)
 def test_control_is_live_and_orange(self):
  s=(R/'Agent/Chat/AIChatViewModel+ToolCountCompaction.swift').read_text()
  self.assertIn('@ObservedObject var vm',s);self.assertIn('Color.orange : ChatColors.secondaryText',s)
  self.assertIn('Text("自动")',s);self.assertIn('Text("手动")',s)
  self.assertIn('ToolCountCompactionControls(vm: vm)',(R/'Views/Chat/AIChatView/AIChatView+NavigationTitle.swift').read_text())
 def test_banner_tracks_real_compaction(self):
  s=(R/'Views/Chat/AIChatView/AIChatView+Banners.swift').read_text()
  self.assertIn('if vm.isCompacting',s);self.assertIn('"正在压缩…"',s)
 def test_opt_in_separate_from_token_threshold(self):
  s=(R/'Agent/Chat/AIChatViewModel.swift').read_text()
  self.assertIn('autoCompactEvery90Tools',s);self.assertIn('autoCompactOnThreshold',s)
if __name__=='__main__':unittest.main(verbosity=2)
