#!/usr/bin/env python3
"""Run unchanged round3 contracts with exact ContentView patch-preimage proof."""
from pathlib import Path
import importlib.util, unittest, json, hashlib
R=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('historical_round3',R/'tools/test-round3-integration.py')
module=importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
ADDITION='''            // Selection is an explicit return-to-list action, including selecting
            // the same project from Development Center inside Settings.
            activeToolSheet = nil
            pendingBackgroundNavigation = nil
            pendingNewChatAfterPop = false; pendingNewChatTargetId = nil
'''
NOTICE_PROJECT_GUARD = '            if let target = SessionAttentionCenter.shared.navigatingSessionID,\n               developmentWorkspace.matchesSelection(sessionID: target) {\n                // Notification navigation, unlike manual project selection,\n                // must not clear the real target being opened in this pass.\n                return\n            }\n'
NOTICE_SHEET_CLOSE = '            activeToolSheet = nil\n            showTerminal = false\n'
NOTICE_TARGET_CLEAR = '            let attentionTarget = SessionAttentionCenter.shared.navigatingSessionID\n            if attentionTarget == sessionId {\n                DispatchQueue.main.async {\n                    if SessionAttentionCenter.shared.navigatingSessionID == sessionId {\n                        SessionAttentionCenter.shared.navigatingSessionID = nil\n                    }\n                }\n            }\n'
class CumulativeRound3(module.Round3):
    def test_input_checksums_and_six_merged_files(self):
        report=json.loads((module.E/'merge-report.json').read_text())
        self.assertTrue(report['allInputSHA256SUMSPassed']);self.assertEqual(report['sourceFilesMerged'],6)
        for row in report['files']:
            with self.subTest(path=row['path']):
                data=(R/row['path']).read_bytes()
                if row['path']=='src/ios/Views/ContentView/ContentView.swift':
                    text=data.decode();self.assertEqual(text.count(ADDITION),1)
                    # All bytes outside the authorized picker return handler
                    # must still match the original historical round3 checksum.
                    text=text.replace(ADDITION,'',1)
                    for current_addition in (NOTICE_PROJECT_GUARD, NOTICE_SHEET_CLOSE, NOTICE_TARGET_CLEAR):
                        self.assertEqual(text.count(current_addition),1)
                        text=text.replace(current_addition,'',1)
                    data=text.encode()
                self.assertEqual(hashlib.sha256(data).hexdigest(),row['mergedSHA256'])
if __name__=='__main__':unittest.main(verbosity=2)
