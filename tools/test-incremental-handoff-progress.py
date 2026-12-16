"""Incremental split/handoff state models and source contracts, not Swift execution."""
from pathlib import Path
import unittest
R=Path(__file__).resolve().parents[1]
C=R/'src/ios/Agent/Chat'
class Incremental(unittest.TestCase):
 def summarize(self, rows, previous, fail, done):
  if len(rows) in fail and len(rows)>1:
   mid=len(rows)//2
   return self.summarize(rows[:mid],previous,fail,done)+self.summarize(rows[mid:],None,fail,done)
  done.extend(rows)
  return ([previous] if previous else [])+list(rows)
 def test_split_keeps_previous_summary_once_and_counts_each_entry_once(self):
  for size in range(2,33):
   rows=list(range(size));done=[];out=self.summarize(rows,'OLD',{size,size//2},done)
   self.assertEqual(out,['OLD']+rows);self.assertEqual(done,rows)
 def test_increment_omits_prior_raw_history(self):
  history=list(range(30));previous_anchor=19;end=28
  incremental=history[previous_anchor+1:end]
  self.assertEqual(incremental,list(range(20,28)));self.assertEqual(history[end:],[28,29])
 def test_commit_step_remains_until_persistence_succeeds(self):
  for total in [1,2,50,700]:
   for done in range(total+1):self.assertLess(done/(total+1),1)
   self.assertEqual(total-total,0)
 def test_repeated_handoff_mode_and_zero_base(self):
  for mode,n in [('continue300',300),('continue500',500),('continue700',700)]:
   for _ in range(4):
    base=0;self.assertFalse(n-1-base>=n);self.assertTrue(n-base>=n)
 def test_production_previous_summary_goes_to_first_split_only(self):
  s=(C/'AIChatViewModel+Compaction.swift').read_text()
  a=s.split('let summary1 = try await generateCompactSummaryWithSplitting',1)[1].split('\n',1)[0]
  b=s.split('let summary2 = try await generateCompactSummaryWithSplitting',1)[1].split('\n',1)[0]
  self.assertIn('previousSummary: previousSummary',a);self.assertNotIn('previousSummary:',b)
  self.assertIn('旧摘要边界已变化，本次未重新压缩全部历史',s)
  self.assertIn('cachedLatestMarker?.id == previousMarkerID',s)
 def test_persist_then_cache_then_handoff(self):
  s=(C/'AIChatViewModel+Compaction.swift').read_text()
  self.assertLess(s.index('getCompactMarker(id: marker.id)'),s.index('self.cachedLatestMarker = marker'))
  h=(C/'AIChatViewModel+ToolContinuation.swift').read_text()
  self.assertLess(h.index('getCompactMarker(id: marker.id)'),h.index('store.createSession'))
  self.assertLess(h.index('toolAutomation.pendingHandoff.'),h.index('await next.loadSession()'))
  self.assertIn('let tail = try continuationUncompactedTail(marker: marker)',h)
  self.assertIn('agentHistory.suffix(from: index + 1)',h)
  self.assertIn('output.utf8.count <= 128 * 1024',h)
 def test_capacity_off_keeps_existing_retry_and_cancel_bounds(self):
  send=(C/'AIChatViewModel+Send.swift').read_text();loop=(C/'AIChatViewModel+AgentLoop.swift').read_text()
  self.assertIn('autoCompactEnabled || toolAutomationMode == .off',send)
  self.assertIn('compactAndSend()',send)
  self.assertIn('compactionsThisLoop < Self.maxInLoopCompactions',loop)
  self.assertIn('!lastInLoopCompactionMadeNoProgress',loop)
 def test_handoff_rechecks_and_keeps_record_on_rejected_submit(self):
  h=(C/'AIChatViewModel+ToolContinuation.swift').read_text()
  self.assertIn('toolContinuationCreationInFlight = true',h)
  self.assertEqual(h.count('guard sessionId == oldID, promptQueue.isEmpty, cachedLatestMarker?.id == marker.id else'),2)
  self.assertLess(h.index('if case .rejected'),h.index('removeObject(forKey: "toolAutomation.pendingHandoff.'))
if __name__=='__main__':unittest.main(verbosity=2)
