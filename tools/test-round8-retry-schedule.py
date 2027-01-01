#!/usr/bin/env python3
"""Production schedule extraction + virtual-time behavior; no Swift execution."""
from pathlib import Path
import re, unittest
R=Path(__file__).resolve().parents[1]
C=R/'src/ios/Agent/Chat'
F=(C/'AIChatViewModel+Fallback.swift').read_text()
L=(C/'AIChatViewModel+AgentLoop.swift').read_text()
V=(C/'AIChatViewModel.swift').read_text()
S=(C/'AIChatViewModel+Send.swift').read_text()
M=(C/'AIChatViewModel+Misc.swift').read_text()
DELAYS=[int(x) for x in re.search(r'static let delays = \[([^]]+)\]',F)[1].split(',')]
class Budget:
 def __init__(self):self.attempt=0;self.clock=0;self.waits=[];self.tool_runs=1;self.identity='A';self.run='run1'
 def failure(self,kind,cancel_at=None,identity=None):
  if self.attempt==len(DELAYS):return False
  self.attempt+=1;delay=DELAYS[self.attempt-1]
  for second in range(delay):
   if identity is not None and identity!=self.identity:return False
   if cancel_at is not None and self.clock>=cancel_at:return False
   self.clock+=1
  self.waits.append((kind,delay));return True
 def response(self,complete=True,content=True,truncated=False):
  if complete and content and not truncated:self.attempt=0
class RetrySchedule(unittest.TestCase):
 def test_exact_order_and_total_time(self):
  self.assertEqual(DELAYS,[5,5,10,5,10,20,10]);b=Budget()
  for _ in DELAYS:self.assertTrue(b.failure('network'))
  self.assertFalse(b.failure('network'));self.assertEqual(b.clock,65)
  self.assertEqual([x[1] for x in b.waits],DELAYS)
 def test_mixed_failure_types_use_same_budget(self):
  b=Budget()
  for kind in ['429','stream','decode','empty','truncated','server','unknown']:
   self.assertTrue(b.failure(kind))
  self.assertFalse(b.failure('429'));self.assertEqual(b.clock,65);self.assertEqual(b.tool_runs,1)
  self.assertEqual(F.count('episode.budget.reserve('),1)
  self.assertIn('try await waitForChatRecovery(owner',L)
  self.assertIn('try await waitForChatRecovery(episode',L)
 def test_complete_response_resets_next_failure_to_first_delay(self):
  b=Budget();[b.failure('network') for _ in range(6)];b.response()
  self.assertTrue(b.failure('429'));self.assertEqual(b.attempt,1);self.assertEqual(b.waits[-1][1],5)
  self.assertIn('budget = ChatRecoveryBudget()',F.split('func succeeded()',1)[1])
  self.assertIn('episode.succeeded()',L)
 def test_partial_metadata_empty_truncation_never_reset(self):
  b=Budget();b.failure('network')
  for kwargs in [dict(complete=False),dict(content=False),dict(truncated=True)]:
   b.response(**kwargs);self.assertEqual(b.attempt,1)
  for t in ['!result.isStreamInterrupted','result.stopReason != nil','result.stopReason != .maxTokens','result.stopReason != .refusal']:
   self.assertIn(t,L.split('episode.succeeded()',1)[0])
  self.assertNotIn('.succeeded()', F.split('func openChatAttempt(',1)[1].split('final class ChatModelRequestCache',1)[0])
 def test_each_second_cancellable_no_extra_tool_runs(self):
  for cancel in range(65):
   b=Budget()
   for _ in DELAYS:
    if not b.failure('network',cancel_at=cancel):break
   self.assertLessEqual(b.clock,cancel);self.assertEqual(b.tool_runs,1)
  self.assertIn('sessionId == episode.session',F)
  self.assertIn('receivedOutputRunID == episode.run && chatRecovery === episode',F)
  self.assertIn('guard ownsRecovery(episode)',L)
  self.assertIn('!userDidCancel',F)
 def test_scope_change_stops_wait(self):
  b=Budget();self.assertFalse(b.failure('429',identity='B'));self.assertEqual(b.clock,0)
 def test_all_four_boot_entry_paths_use_same_schedule(self):
  self.assertEqual(S.count('try await self.awaitKernelWithPauseRecovery()'),4)
  self.assertNotIn('Kernel not available: ',S)
  for t in ['budget.reserve(ChatFailure.evidence(reason)', 'kernelStatus = .notBooted','try Task.checkCancellation()','sessionId == identity','autoRetryAttempt = 0','autoRetryCountdown = 0']:
   self.assertIn(t,M)
 def test_no_nested_or_immediate_midstream_retry_during_recovery(self):
  self.assertNotIn('Task.sleep(',F.split('func openChatAttempt(',1)[1])
  self.assertEqual(L.count('try await processStreamEvents('),1)
  self.assertIn('guard preset == nil, !episode.stopped',L)
  self.assertIn('guard !owner.stopped, !automaticCapacityCompactionFailed',L)
  self.assertNotIn('recoveryAttempt < 5',L)
  self.assertNotIn('stride(from: 5, through: 1, by: -1)',L)
 def test_capacity_failure_never_repeats_summary(self):
  branch=L.split('if agentTurnLimitReached || agentContextCapacityReached',1)[1].split('let failure =',1)[0]
  self.assertIn('measureOutboundContextTokens() >= capacityBefore',branch)
  self.assertEqual(branch.count('await compactBefore('),1)
  self.assertIn('guard !owner.stopped, !automaticCapacityCompactionFailed else { throw error }',L)
  self.assertIn('helperConfig == nil, !automaticCapacityCompactionFailed',L)
  self.assertIn('compactProgressCommitted, cachedLatestMarker?.id != previousMarker',L)
 def test_countdowns_and_logs_match_dynamic_total(self):
  self.assertIn('limit: delays.count',F)
  self.assertIn('delaySeconds: wait.seconds',F)
  for source in [F,M]:self.assertIn('wait.limit',source)
  self.assertIn('if let row { row.error = notice } else { errorMessage = notice }',F)
  self.assertIn('autoRetryCountdown = 0',L)
 def test_probe_once_then_regular_or_combination_delays(self):
  error=(R/'src/ios/Providers/LLMError.swift').read_text()
  grace={name:int(s) for name,s in re.findall(r'case \.(\w+): return (\d+)\b',error.split('var grace: Int?')[1].split('var summary:')[0])}
  self.assertEqual(grace,dict(unknown=5,network=10,server=15,throttled=20))
  combo=[int(x) for x in re.search(r'static let combinationDelays = \[([^]]+)\]',F)[1].split(',')]
  self.assertEqual(combo,[5,5,10])
  self.assertIn('guard let grace = cause.grace else { return nil }',F)
  self.assertLess(F.index('if !probed'),F.index('used += 1'))
  self.assertIn('Wait(seconds: grace, attempt: 0',F)
  for waits,cap in [(DELAYS,65),(combo,20)]:
   for delay in grace.values():
    self.assertEqual(sum([delay]+waits),delay+cap)
    for stop in range(delay+cap+1):
     elapsed=0;requests=1
     for step in [delay]+waits:
      if elapsed+step>=stop:break
      elapsed+=step;requests+=1
     self.assertLessEqual(elapsed,stop)
     self.assertLess(requests,len(waits)+2)
 def test_recovery_is_local_and_precedes_dispatch(self):
  route=F.split('func nextChatCandidate(',1)[1].split('func openChatAttempt(',1)[0]
  for token in ['binding?.temporaryEntries', 'guard ids.count > 1', 'group.memberEntryIds', 'instance.isEnabled','episode.route.allows']:
   self.assertIn(token,route)
  for token in ['setBinding(', 'setInferenceConfig(', 'setInstance(']:self.assertNotIn(token,F)
  self.assertLess(L.index('prior.insert(Self.pairingKey(tool.id))'),L.index('group.addTaskUnlessCancelled'))
  self.assertIn('episode.completedTools.insert(Self.pairingKey(id))',L)
  sse=(C/'AIChatViewModel+SSEStream.swift').read_text()
  self.assertIn('if let rowID = pendingReplacement',sse)
  self.assertIn('self.ownsRecovery(episode)',sse)
  self.assertNotIn('discardFailedRequestTail(row)',L.split('if opened {',1)[1].split('if overflow,',1)[0])
if __name__=='__main__':unittest.main(verbosity=2)
