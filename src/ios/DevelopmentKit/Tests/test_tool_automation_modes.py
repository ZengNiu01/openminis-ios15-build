"""Portable mode/state model and source contract regressions; NOT Swift/Xcode execution."""
from pathlib import Path
import unittest
R=Path(__file__).resolve().parents[4]/'src/ios'
MODES={'off':None,'compact85':85,'compact90':90,'compact200':200,'compact300':300,'continue300':300,'continue500':500,'continue700':700}
def due(mode,active,total,manual=False,handoff=False,busy=False):
 if busy:return False
 return manual or handoff or MODES[mode] is not None and active>=MODES[mode]
class Automation(unittest.TestCase):
 def test_all_thresholds(self):
  for mode,n in MODES.items():
   if n is None:self.assertFalse(due(mode,999,999));continue
   self.assertFalse(due(mode,n-1,n-1));self.assertTrue(due(mode,n,n));self.assertTrue(due(mode,n+2,n+2))
 def test_compact300_and_continue300_different(self):
  self.assertFalse(due('compact300',5,302));self.assertFalse(due('continue300',5,302));self.assertTrue(due('continue300',300,302))
 def test_manual_and_immediate(self):self.assertTrue(due('off',1,1,manual=True));self.assertTrue(due('off',1,1,handoff=True))
 def test_non_reentrant(self):self.assertFalse(due('continue300',300,300,handoff=True,busy=True))
 def test_inherited_repeated_handoff(self):
  mode='continue500'
  for _ in range(3):
   self.assertFalse(due(mode,0,0));self.assertTrue(due(mode,501,501));mode=str(mode)
 def test_menu_checkmark_and_disabled_during_handoff(self):
  s=(R/'Agent/Chat/AIChatViewModel+ToolCountCompaction.swift').read_text()
  for term in ['ToolAutomationModeSheet(vm: vm)','ToolCountAutomationMode.allCases','Image(systemName: "checkmark")','Button("新会话续接")','vm.toolAutomationMode != .off ? Color.orange','vm.isCompacting || vm.toolContinuationBusy']:self.assertIn(term,s)
 def test_persistent_per_session_and_legacy_migration(self):
  s=(R/'Agent/Chat/ToolCountAutomationMode.swift').read_text()
  for term in ['toolAutomation.mode.', 'toolAutomation.seamless.', 'toolAutomation.customThreshold.', '"compact30", "compact50", "compact70"', 'return .compact85', 'guard let sessionID else { return .off }']: self.assertIn(term,s)
  for term in ['toolAutomation.defaultMode','autoCompactEvery90Tools', 'toolAutomation.turnBase.']:self.assertNotIn(term,s)
 def test_summary_failure_creates_no_session(self):
  s=(R/'Agent/Chat/AIChatViewModel+ToolCountCompaction.swift').read_text()
  self.assertLess(s.index('guard cachedLatestMarker?.id != before'),s.index('try await continueToolTaskInNewSession'))
 def test_mode_bound_before_new_request(self):
  s=(R/'Agent/Chat/AIChatViewModel+ToolContinuation.swift').read_text()
  self.assertLess(s.index('toolAutomation.mode.'),s.index('next.submitProgrammaticPrompt'))
  self.assertIn('next.toolAutomationMode = mode',s);self.assertIn('next.toolAutomationCountBase = 0',s)
 def test_project_model_and_inference_inheritance(self):
  s=(R/'Agent/Chat/AIChatViewModel+ToolContinuation.swift').read_text()
  for term in ['binding.primarySource','binding.subModelSource','config.inferenceConfig(for: oldID)','DevelopmentWorkspaceStore.shared.bind','setMemoryEnabled']:self.assertIn(term,s)
 def test_no_silent_duplicate(self):
  s=(R/'Agent/Chat/AIChatViewModel+ToolContinuation.swift').read_text()
  self.assertLess(s.index('toolAutomation.successor.'),s.index('store.createSession'))
  self.assertIn('toolAutomation.pendingHandoff.',s);self.assertIn('case .rejected',s)
 def test_loop_exits_source_on_handoff(self):
  s=(R/'Agent/Chat/AIChatViewModel+AgentLoop.swift').read_text()
  self.assertIn('if toolContinuationTargetID != nil {',s);self.assertIn('break loopLabel',s)
  self.assertIn('if toolContinuationTargetID == nil { _ = try await compactToolCountBoundaryIfNeeded() }',s)
 def test_no_draft_or_queue_loss(self):
  s=(R/'Agent/Chat/AIChatViewModel+ToolContinuation.swift').read_text()
  self.assertIn('guard promptQueue.isEmpty',s);self.assertIn('next.inputText = prompt',s)
  self.assertNotIn('promptQueue.removeAll',s)
 def test_stop_prevents_dispatch(self):
  s=(R/'Agent/Chat/AIChatViewModel+ToolContinuation.swift').read_text()
  dispatch=s.index('next.submitProgrammaticPrompt');self.assertGreater(s.rfind('try Task.checkCancellation()',0,dispatch),s.index('await next.loadSession()'))
 def test_new_sources_are_registered(self):
  pbx=(R/'Minis.xcodeproj/project.pbxproj').read_text()
  for name in ['AIChatViewModel+ToolCountCompaction.swift','AIChatViewModel+ToolContinuation.swift','ToolCountAutomationMode.swift']:
   self.assertIn(name+' in Sources',pbx);self.assertIn('path = "'+name+'"',pbx)
 def test_clear_menu_and_capacity_off_auto(self):
  t=(R/'Agent/Chat/ToolCountAutomationMode.swift').read_text()
  for x in ['case .off: return "关闭自动"','不按轮次触发；上下文快满时自动压缩并继续',r'default: return "每 \(threshold(scope: scope) ?? 85) 轮自动压缩"','当前会话压缩，成功后继续，可重复','按模型回复轮次触发；摘要成功后新建会话继续，继承此模式，新会话从零累计','case .compact85: return 85','case .continue700: return 700','700 轮后新会话续接']:self.assertIn(x,t)
  s=(R/'Agent/Chat/AIChatViewModel+ToolCountCompaction.swift').read_text()
  for x in ['mode.detail','Text(mode.detail).font(.caption)','accessibilityValue','.lineLimit(nil)','fixedSize(horizontal: false, vertical: true)']:self.assertIn(x,s)
  b=(R/'Views/Chat/AIChatView/AIChatView+Banners.swift').read_text()
  for x in [r'共 \(vm.compactProgressTotal) 条摘要','SummaryCharacterActivityBar(characters: vm.compactSummaryCharacters)','CompactionProgressBar(fraction: vm.compactProgressFraction)','vm.compactProgressPhase']:self.assertIn(x,b)
  # [T-compact-progress] 时间轴进度条：流式生成摘要期间也要显示真正的进度条，
  # 不能被 if/else 换成只有活动条（那正是"进度条不走"的旧毛病）。
  self.assertNotIn('if vm.compactSummaryStreaming {\n                            // No known summary length',b)
 def test_increment_progress_uses_real_entries_and_persist(self):
  s=(R/'Agent/Chat/AIChatViewModel+Compaction.swift').read_text()
  for x in ['compactProgressTotal = historyCount','generateCompactSummaryWithSplitting(','compactProgressCompleted = min(','previousSummary: previousSummary','insertCompactMarker(marker)','persistedMarker.summary == marker.summary','getCompactMarker(id: marker.id)','compactProgressCommitted = true']:self.assertIn(x,s)
  # [T-compact-progress] 进度条改走时间轴，旧的纯条数公式（完成条数/(总条数+1)）已移除；
  # 现在要求在 CompactTimeEstimate.progressFraction 里，且视图不再自己算分数。
  v=(R/'Agent/Chat/AIChatViewModel.swift').read_text()
  self.assertIn('CompactTimeEstimate.progressFraction(',v)
  self.assertNotIn('let fraction = Double(compactProgressCompleted) / Double(compactProgressTotal + 1)',v)
  e=(R/'Agent/Chat/CompactTimeEstimate.swift').read_text()
  for x in ['static func progressFraction(','committed: Bool) -> Double','let timeAxis = min(0.97,','return max(countAxis, timeAxis)']:self.assertIn(x,e)
 def test_uncompacted_tail_travels_with_marker(self):
  s=(R/'Agent/Chat/AIChatViewModel+ToolContinuation.swift').read_text()
  for x in ['continuationUncompactedTail(marker: marker)','<uncompacted-tail>','toolContinuationCreationInFlight = true','guard sessionId == oldID, promptQueue.isEmpty, cachedLatestMarker?.id == marker.id else','getCompactMarker(id: marker.id)']:self.assertIn(x,s)
 def test_actual_banner(self):
  s=(R/'Views/Chat/AIChatView/AIChatView+Banners.swift').read_text();self.assertIn('正在整理续接上下文…',s)
if __name__=='__main__':unittest.main(verbosity=2)
