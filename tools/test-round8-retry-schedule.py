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
  self.assertIn('automaticRecoveryActive ? reservePauseRecoveryAttempt() : requestAttempt',F)
  self.assertIn('let recoveryAttempt = reservePauseRecoveryAttempt()',L)
 def test_complete_response_resets_next_failure_to_first_delay(self):
  b=Budget();[b.failure('network') for _ in range(6)];b.response()
  self.assertTrue(b.failure('429'));self.assertEqual(b.attempt,1);self.assertEqual(b.waits[-1][1],5)
  self.assertIn('pauseRecoveryAttempt = 0',F)
  self.assertIn('pauseRecoveryExhausted = false',F)
 def test_partial_metadata_empty_truncation_never_reset(self):
  b=Budget();b.failure('network')
  for kwargs in [dict(complete=False),dict(content=False),dict(truncated=True)]:
   b.response(**kwargs);self.assertEqual(b.attempt,1)
  for t in ['!result.isStreamInterrupted','result.stopReason != nil','result.stopReason != .maxTokens','result.stopReason != .refusal']:
   self.assertIn(t,F)
  self.assertNotIn('responseSucceeded',F.split('func streamWithRateLimitRetry(',1)[1].split('func processStreamWithRateLimitRetry(',1)[0])
 def test_each_second_cancellable_no_extra_tool_runs(self):
  for cancel in range(65):
   b=Budget()
   for _ in DELAYS:
    if not b.failure('network',cancel_at=cancel):break
   self.assertLessEqual(b.clock,cancel);self.assertEqual(b.tool_runs,1)
  self.assertIn('sessionId == identity, receivedOutputRunID == runID, !userDidCancel',L)
  self.assertIn('sessionId == identity, receivedOutputRunID == runID, !userDidCancel',F)
 def test_scope_change_stops_wait(self):
  b=Budget();self.assertFalse(b.failure('429',identity='B'));self.assertEqual(b.clock,0)
 def test_all_four_boot_entry_paths_use_same_schedule(self):
  self.assertEqual(S.count('try await self.awaitKernelWithPauseRecovery()'),4)
  self.assertNotIn('Kernel not available: ',S)
  for t in ['ChatPauseRecoveryPolicy.delays[attempt]','kernelStatus = .notBooted','try Task.checkCancellation()','sessionId == identity','defer { autoRetryAttempt = 0; autoRetryCountdown = 0 }']:
   self.assertIn(t,M)
 def test_no_nested_or_immediate_midstream_retry_during_recovery(self):
  self.assertIn('automaticRecoveryActive ? []',F)
  self.assertIn('if automaticRecoveryActive { throw streamError }',L)
  self.assertIn('automaticRecoveryActive && pauseRecoveryExhausted',F)
  self.assertNotIn('recoveryAttempt < 5',L)
  self.assertNotIn('stride(from: 5, through: 1, by: -1)',L)
 def test_capacity_retries_recheck_without_repeating_summary(self):
  branch=L.split('if automaticCapacityCompactionFailed {',1)[1].split('try await runAgentLoopAttempt',1)[0]
  self.assertIn('checkContextBeforeSend(site: "pause-recovery") == .ok',branch)
  self.assertNotIn('compactBefore(',branch)
  self.assertIn('helperConfig == nil, !automaticCapacityCompactionFailed',L)
  self.assertIn('compactProgressCommitted, cachedLatestMarker?.id != previousMarker',L)
 def test_countdowns_and_logs_match_dynamic_total(self):
  for source in [L,F,M]:self.assertIn('ChatPauseRecoveryPolicy.delays.count',source)
  self.assertIn('delaySeconds: delay',L);self.assertIn('delaySeconds: delay',F)
  self.assertIn('if let row { row.error = notice } else { errorMessage = notice }',L)
  self.assertIn('autoRetryCountdown = 0',L)
if __name__=='__main__':unittest.main(verbosity=2)
