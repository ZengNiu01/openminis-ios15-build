#!/usr/bin/env python3
"""Portable behavior/source contracts; not Swift/Xcode/device execution."""
from pathlib import Path
import unittest, uuid
R=Path(__file__).resolve().parents[1]
class Tally:
    # Independent executable behavior specification for the display accounting.
    def __init__(self): self.reset()
    def reset(self):
        self.run=uuid.uuid4(); self.ended=0; self.shown=0; self.seen=set()
    def update(self,run,stream,estimate,reported=0,end=False):
        if run!=self.run or stream in self.seen:return
        if end:
            self.seen.add(stream);self.ended+=reported if reported>0 else max(0,estimate)
            target=self.ended
        else:target=self.ended+max(0,estimate)
        self.shown=max(self.shown,target)
class CounterAndImport(unittest.TestCase):
    def test_multiple_responses_share_run_and_idle_does_not_zero(self):
        t=Tally();r=t.run
        t.update(r,'one',400);self.assertEqual(t.shown,400)
        t.update(r,'one',400,reported=420,end=True)
        t.update(r,'two',0);self.assertEqual(t.shown,420)
        t.update(r,'two',30);self.assertEqual(t.shown,450)
        t.update(r,'two',30,end=True);self.assertEqual(t.shown,450)
        for _ in range(10):t.update(r,'three',0)
        self.assertEqual(t.shown,450)
    def test_retry_does_not_double_commit_or_drop_visible_count(self):
        t=Tally();r=t.run;t.update(r,'old',400)
        t.update(r,'retry',0);self.assertEqual(t.shown,400)
        t.update(r,'retry',20,reported=50,end=True)
        t.update(r,'retry',20,reported=50,end=True)
        self.assertEqual(t.ended,50);self.assertEqual(t.shown,400)
        t.update(r,'next',400,reported=420,end=True)
        self.assertEqual(t.shown,470);self.assertEqual(t.ended,470)
    def test_provider_downward_correction_retains_visible_high_water(self):
        t=Tally();r=t.run;t.update(r,'one',400);t.update(r,'one',400,reported=300,end=True)
        self.assertEqual(t.shown,400);self.assertEqual(t.ended,300)
        t.update(r,'two',120);self.assertEqual(t.shown,420)
    def test_run_reset_rejects_late_previous_response(self):
        t=Tally();old=t.run;t.update(old,'one',100);t.reset()
        t.update(old,'late',900,end=True);self.assertEqual(t.shown,0)
        t.update(t.run,'new',10);self.assertEqual(t.shown,10)
    def test_weighted_estimate_matches_upstream(self):
        def count(s):return sum(.25 if ord(c)<128 else 1 for c in s)
        self.assertEqual(count('abcd你好'),3)
        self.assertEqual(count('😀'),1)
        self.assertEqual(count('12345678'),2)
        upstream=(R/'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinProtocol/Operations/TokenEstimate.swift').read_text()
        self.assertIn('Double(ascii) / 4 + Double(other)',upstream)
        stream=(R/'src/ios/Agent/Chat/AIChatViewModel+SSEStream.swift').read_text()
        self.assertIn('$1.isASCII ? 0.25 : 1.0',stream)
        self.assertIn('receivedEstimate += outputEstimate(text)',stream)
        self.assertIn('outputEstimate(accumulated.dropFirst(previous.count))',stream)
    def test_no_msg_index_overwrite_or_processing_reset(self):
        vm=(R/'src/ios/Agent/Chat/AIChatViewModel.swift').read_text()
        stream=(R/'src/ios/Agent/Chat/AIChatViewModel+SSEStream.swift').read_text()
        loop=(R/'src/ios/Agent/Chat/AIChatViewModel+AgentLoop.swift').read_text()
        self.assertNotIn('receivedOutputStreams',vm)
        self.assertNotIn('receivedStreamID = msgIdx',stream)
        self.assertIn('let receivedStreamID = UUID()',stream)
        self.assertEqual(loop.count('beginReceivedOutputRun()'),1)
        self.assertNotIn('receivedOutputTokens = 0',vm.split('@Published var isProcessing = false {',1)[1].split('///',1)[0])
        self.assertIn('if total > receivedOutputTokens',vm)
        self.assertIn('run == receivedOutputRunID',vm)
    def test_view_pacing_is_bounded_and_stops(self):
        s=(R/'src/ios/Views/Chat/AIChatView/AIChatView+MessagesArea.swift').read_text()
        for term in ['running ? 5.0 : 0.5','Timer(timeInterval: 0.1','current >= Double(target)','timer?.invalidate()','UIAccessibility.isReduceMotionEnabled','if window == nil']:
            self.assertIn(term,s)
        self.assertNotIn('receivedOutputTokens +=',s)
    def test_host_injects_bound_id_and_worker_uses_exclusive_current_root(self):
        runtime=(R/'src/ios/DevelopmentKit/DevelopmentRuntime.swift').read_text()
        worker=(R/'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinEnvironment/SourceArchiveImport.swift').read_text()
        schema=(R/'src/ios/DevelopmentKit/DevelopmentOperations+Coverage.swift').read_text()
        self.assertIn('bound.targetProjectID = currentProject',runtime)
        self.assertIn('.sourceArchiveImport: "source fileName projectName"',schema)
        self.assertIn('renameatx_np(AT_FDCWD, source.path, rootFD, "Source", UInt32(RENAME_EXCL))',worker)
        self.assertLess(worker.index('if let projectID = request.targetProjectID'),worker.index('createEmpty(name:'))
        existing=worker.split('private func placeInExistingProject',1)[1].split('private func snapshot',1)[0]
        self.assertNotIn('createEmpty',existing)
        self.assertIn('O_DIRECTORY | O_NOFOLLOW',existing)
        self.assertIn('errno == EEXIST || errno == ENOTEMPTY',existing)
    def test_old_worker_result_never_rebinds_existing_chat(self):
        s=(R/'src/ios/DevelopmentKit/DevelopmentSourceImportBindings.swift').read_text()
        branch=s.split('if result["importedIntoExistingProject"]',1)[1].split('let store =',1)[0]
        self.assertIn('bindingUnchanged',branch)
        self.assertNotIn('store.bind(',branch)
        self.assertIn('previous != id',branch)
if __name__=='__main__': unittest.main(verbosity=2)
