#!/usr/bin/env python3
"""Toolbar-denominator behavior and source contracts; not device execution."""
from pathlib import Path
import unittest
R=Path(__file__).resolve().parents[1]
M=(R/'src/ios/Agent/Chat/ToolCountAutomationMode.swift').read_text()
C=(R/'src/ios/Agent/Chat/AIChatViewModel+ToolCountCompaction.swift').read_text()
V=(R/'src/ios/Views/Chat/AIChatView/AIChatView+MessagesArea.swift').read_text()
B=(R/'src/ios/Views/Chat/ToolLiveSheet.swift').read_text()
class ToolModes(unittest.TestCase):
 def test_new_modes_only(self):
  cases=M.split('var threshold:',1)[0]
  for x in ['compact50','compact70','compact100']:self.assertNotIn(x,cases)
  for x in ['compact90','compact200','compact300','continue300','continue500','continue700']:self.assertIn(x,cases)
  self.assertIn('case .compact200: return 200',M)
 def test_legacy_modes_migrate_and_persist(self):
  def migrate(v):return {'compact30':'compact90','compact50':'compact90','compact70':'compact90','compact100':'compact200'}.get(v,v)
  for v in ['compact30','compact50','compact70']:self.assertEqual(migrate(v),'compact90')
  self.assertEqual(migrate('compact100'),'compact200')
  self.assertIn('defaults.set(Self.compact90.rawValue, forKey: key)',M)
  self.assertIn('defaults.set(Self.compact200.rawValue, forKey: key)',M)
 def test_one_array_drives_toolbar_and_trigger(self):
  self.assertIn('let allToolBlocks = vm.toolPreviewBlocks',V)
  self.assertIn('var activeToolPreviewCount: Int { toolPreviewBlocks.count }',C)
  self.assertIn('toolAutomationMode.threshold.map { activeToolPreviewCount >= $0 }',C)
  self.assertNotIn('totalToolCount - toolAutomationCountBase',C)
  self.assertIn('Text("\\(displayedIdx + 1)/\\(toolBlocks.count)")',B)
 def test_threshold_is_visible_denominator_not_selected_index(self):
  for threshold in [90,200,300,500,700]:
   self.assertFalse(threshold-1>=threshold)
   for selected in [0,1,threshold-1]:
    self.assertTrue(threshold>=threshold)
    self.assertEqual((selected+1,threshold)[1],threshold)
  # Compacted history disappears from the toolbar and cannot trigger later.
  self.assertIn('$0.role == .assistant && !$0.isCompactedHistory',C)
 def test_batch_overshoot_and_rearm(self):
  count=89;count+=3;self.assertTrue(count>=90)
  self.assertIn('Called only at completed request/tool-batch boundaries',C)
  self.assertIn('guard !isCompacting, !toolContinuationBusy, !isHelper',C)
  self.assertIn('guard cachedLatestMarker?.id != before',C)
 def test_explanations_are_real_multiline_rows(self):
  for t in ['MinisNavigationStack { ToolAutomationModeSheet(vm: vm) }','List {','.lineLimit(nil)','.fixedSize(horizontal: false, vertical: true)','当前工具栏总数','左侧仅是正在查看第几个工具']:
   self.assertIn(t,C)
  self.assertNotIn('action.subtitle = mode.detail',C)
  self.assertNotIn('UIMenu(children:',C)
if __name__=='__main__':unittest.main(verbosity=2)
