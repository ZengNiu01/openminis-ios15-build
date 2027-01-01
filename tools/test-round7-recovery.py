#!/usr/bin/env python3
"""Recovery state/source contracts, not native Swift or device execution."""
from pathlib import Path
import unittest
R=Path(__file__).resolve().parents[1]
class Recovery(unittest.TestCase):
 def text(self,n):return (R/n).read_text()
 def test_seven_retry_schedule_and_shared_budget(self):
  fallback=self.text('src/ios/Agent/Chat/AIChatViewModel+Fallback.swift')
  loop=self.text('src/ios/Agent/Chat/AIChatViewModel+AgentLoop.swift')
  self.assertIn('static let delays = [5, 5, 10, 5, 10, 20, 10]',fallback)
  self.assertIn('try await waitForChatRecovery(owner',loop)
  self.assertIn('try await waitForChatRecovery(episode',loop)
  self.assertIn('stride(from: wait.seconds, through: 1, by: -1)',fallback)
  self.assertIn('!userDidCancel',fallback)
  self.assertEqual(fallback.count('episode.budget.reserve('),1)
 def test_continuation_uses_committed_history_and_same_session(self):
  s=self.text('src/ios/Agent/Chat/AIChatViewModel+AgentLoop.swift')
  wrapper=s.split('func runAgentLoop(',1)[1].split('private func runAgentLoopAttempt',1)[0]
  self.assertEqual(wrapper.count('beginReceivedOutputRun()'),1)
  self.assertIn('try requireRecoveryOwner(owner, row: row)',wrapper)
  self.assertIn('discardFailedRequestTail(finalRow)',wrapper)
  self.assertIn('resumeBlocks = finalRow.blocks.count',wrapper)
  self.assertNotIn('send()',wrapper)
  self.assertNotIn('executeTool',wrapper)
  f=self.text('src/ios/Agent/Chat/AIChatViewModel+Fallback.swift')
  self.assertIn('sessionId == episode.session',f)
  self.assertIn('receivedOutputRunID == episode.run',f)
  self.assertEqual(f.count('request.provider.streamAgentMessage('),1)
 def test_capacity_compaction_requires_new_committed_marker(self):
  s=self.text('src/ios/Agent/Chat/AIChatViewModel+AgentLoop.swift')
  branch=s.split('if agentTurnLimitReached || agentContextCapacityReached',1)[1].split('let failure =',1)[0]
  for t in ['compactBefore(anchor, allowDuringProcessing: true)','compactProgressCommitted, cachedLatestMarker?.id != previousMarker','measureOutboundContextTokens() >= capacityBefore','automaticCapacityCompactionFailed = true','resumeIndex = nil','continue']:
   self.assertIn(t,branch)
  self.assertNotIn('continueToolTaskInNewSession',branch)
 def test_ack_does_not_rearm_compaction_and_details_owns_sheet_outside_card(self):
  s=self.text('src/ios/Agent/Chat/AIChatViewModel+ToolCountCompaction.swift')
  branch=s.split('func dismissToolCountCompactionNotice()',1)[1].split('private var raw',1)[0]
  self.assertIn('toolAutomation.dismissedDiagnostic.',branch)
  self.assertNotIn('toolCountAutomaticCompactionSuppressed = false',branch)
  banners=self.text('src/ios/Views/Chat/AIChatView/AIChatView+Banners.swift')
  self.assertIn('Button("知道了") { vm.dismissToolCountCompactionNotice() }',banners)
  self.assertIn('skippedCompactionDetails = diagnostic\n                            vm.dismissToolCountCompactionNotice()',banners)
  self.assertIn('ChatErrorDetailsSheet(error: details)',banners)
 def test_thinking_has_single_nonanimated_follow_and_fixed_capped_height(self):
  s=self.text('src/ios/Agent/Chat/AIChatViewModel+SSEStream.swift')
  branch=s.split('case .thinkingDelta(let text):',1)[1].split('case .reasoningContent',1)[0]
  self.assertNotIn('scrollToBottomSignal.send()',branch)
  self.assertNotIn('publishUnlessTransitioning()',branch)
  self.assertIn('transaction.disablesAnimations = true',branch)
  view=self.text('src/ios/Views/Chat/AssistantBlockView.swift')
  self.assertIn('lastReportedBodyHeight >= Self.bodyMaxHeight ? Self.bodyMaxHeight : nil',view)
  follow=view.split('.onChange(of: block.content.count)',1)[1].split('.onChange(of: isStreaming)',1)[0]
  self.assertNotIn('withAnimation',follow)
  self.assertIn('withTransaction(transaction)',follow)
 def test_counter_is_larger_and_has_no_visible_estimate_symbol(self):
  s=self.text('src/ios/Views/Chat/AIChatView/AIChatView+MessagesArea.swift')
  self.assertIn('let next = count.formatted(.number)',s)
  self.assertNotIn('let next = (estimated ? "≈"',s)
  self.assertIn('ofSize: 13, weight: .regular',s)
  self.assertIn('offset(y: 14)',s)
if __name__=='__main__':unittest.main(verbosity=2)
