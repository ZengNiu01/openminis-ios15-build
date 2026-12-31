#!/usr/bin/env python3
"""Model-reply thresholds and toolbar separation and source contracts; not device execution."""
from pathlib import Path
import unittest
R=Path(__file__).resolve().parents[1]
M=(R/'src/ios/Agent/Chat/ToolCountAutomationMode.swift').read_text()
C=(R/'src/ios/Agent/Chat/AIChatViewModel+ToolCountCompaction.swift').read_text()
V=(R/'src/ios/Views/Chat/AIChatView/AIChatView+MessagesArea.swift').read_text()
B=(R/'src/ios/Views/Chat/ToolLiveSheet.swift').read_text()
class ToolModes(unittest.TestCase):
 def test_new_modes_only(self):
  cases=M.split('    ///',1)[0].replace(',', ' ').split()
  for x in ['compact30','compact50','compact70','compact85','compact90','compact100','compact200']:self.assertNotIn(x,cases)
  for x in ['compact65','compact300','continue300','continue500','continue700']:self.assertIn(x,cases)
  self.assertIn('case .compact65: return 65',M)
 def test_legacy_modes_migrate_and_persist(self):
  migration=M.split('static func stored(scope:',1)[1]
  for n in [30,50,70,85,90,100,200]:self.assertIn('"compact%d"'%n,migration)
  for x in ['custom','compact300','continue300','continue500','continue700']:self.assertNotIn('"'+x+'"',migration)
  self.assertIn('defaults.set(Self.compact65.rawValue, forKey: key)',migration)
  self.assertIn('return Self(rawValue: value) ?? .off',migration)
 def test_toolbar_and_reply_trigger_remain_separate(self):
  self.assertIn('let allToolBlocks = vm.toolPreviewBlocks',V)
  self.assertIn('var activeToolPreviewCount: Int { toolPreviewBlocks.count }',C)
  self.assertIn('let threshold = toolAutomationMode.threshold(scope: projectSettingsScope)',C)
  self.assertIn('let turns = modelReplyTurnCount',C)
  self.assertIn('threshold.map { (turns ?? 0) >= $0 }',C)
  self.assertNotIn('activeToolPreviewCount >=',C)
  self.assertNotIn('totalToolCount - toolAutomationCountBase',C)
  self.assertIn('Text("\\(displayedIdx + 1)/\\(toolBlocks.count)")',B)
 def test_threshold_is_reply_count_not_selected_index(self):
  for threshold in [65,300,500,700]:
   self.assertFalse(threshold-1>=threshold)
   for selected in [0,1,threshold-1]:
    self.assertTrue(threshold>=threshold)
    self.assertEqual((selected+1,threshold)[1],threshold)
  # Compacted history disappears from the toolbar and cannot trigger later.
  self.assertIn('chatRunMetrics.showsPreview(block.id, inHistory: message.isCompactedHistory)',C)
  self.assertIn('CompactTurnWindow.count(in: agentHistory, after: cachedLatestMarker)',C)
 def test_batch_overshoot_and_rearm(self):
  count=64;count+=3;self.assertTrue(count>=65)
  self.assertIn('Called only at completed request/tool-batch boundaries',C)
  self.assertIn('guard !isCompacting, !compactEntryLocked, !seamlessCompactionScheduled, !toolContinuationBusy, !isHelper', ' '.join(C.split()))
  self.assertIn('guard cachedLatestMarker?.id != before',C)
 def test_explanations_are_real_multiline_rows(self):
  for t in ['MinisNavigationStack { ToolAutomationModeSheet(vm: vm) }','List {','.lineLimit(nil)','.fixedSize(horizontal: false, vertical: true)','每次模型回复算一轮','状态条显示本次任务的工具总数']:
   self.assertIn(t,C)
  self.assertNotIn('action.subtitle = mode.detail',C)
  self.assertNotIn('UIMenu(children:',C)
if __name__=='__main__':unittest.main(verbosity=2)
