"""Source-contract tests for the iOS 16.1 ActivityKit port; not SDK compilation."""
from pathlib import Path
import hashlib
import importlib.util
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
MANAGER = ROOT / 'src/ios/Agent/Background/AgentLiveActivityManager.swift'

class ActivityKitBackportTests(unittest.TestCase):
    def setUp(self):
        self.text = MANAGER.read_text()
        self.shim, self.manager = self.text.split('@MainActor\nfinal class AgentLiveActivityManager', 1)

    def test_creation_update_end_have_real_old_and_new_overloads(self):
        self.assertEqual(self.shim.count('if #available(iOS 16.2, *)'), 3)
        for marker in ('contentState: content.state', 'await update(using: content.state)',
                       'await end(using: content.state, dismissalPolicy: dismissalPolicy)',
                       'content: ActivityContent(state:', 'await update(ActivityContent(state:',
                       'await end(ActivityContent(state:'):
            self.assertIn(marker, self.shim)

    def test_every_manager_call_uses_dispatcher(self):
        self.assertEqual(self.manager.count('try Activity.minisRequest('), 4)
        self.assertEqual(len(re.findall(r'await \w+\.minisEnd\(', self.manager)), 6)
        self.assertEqual(len(re.findall(r'await \w+\.minisUpdate\(', self.manager)), 2)
        self.assertEqual(self.manager.count('MinisActivityContent('), 10)
        self.assertNotRegex(self.manager, r'(?<!Minis)ActivityContent\(')
        self.assertNotRegex(self.manager, r'await \w+\.(end|update)\(')
        self.assertNotIn('try Activity.request(', self.manager)
        self.assertNotIn('#available(iOS 16.2, *)', self.manager)

    def test_runtime_hardening_and_privacy_are_not_removed(self):
        for marker in ('targetEnvironment(macCatalyst)', 'isiOSAppOnMac',
                       'UIDevice.current.userInterfaceIdiom == .pad',
                       'guard #available(iOS 17.0, *)', 'dlopen(', 'dlsym(',
                       'guard #available(iOS 16.1, *)', 'redacted',
                       'deletedSessionIds', 'pendingPushWorkItem?.cancel()',
                       'awaitingDismissal', 'isFinishing', 'withAudioState('):
            self.assertIn(marker, self.manager)

    def test_wire_model_is_identical_apart_from_availability(self):
        text = (ROOT / 'src/ios/Shared/AgentActivityAttributes.swift').read_text()
        restored = text.replace('@available(iOS 16.1, *)', '@available(iOS 16.2, *)')
        self.assertEqual(hashlib.sha256(restored.encode()).hexdigest(), MODEL_BASELINE_SHA256)

    def test_widget_still_contains_all_views_and_matches_supported_os(self):
        text = (ROOT / 'src/ios/AgentWidget/AgentLiveActivityWidget.swift').read_text()
        restored = text.replace('iOSApplicationExtension 16.1', 'iOSApplicationExtension 16.2').replace('iOS 16.1', 'iOS 16.2')
        self.assertEqual(hashlib.sha256(restored.encode()).hexdigest(), WIDGET_BASELINE_SHA256)
        entry = (ROOT / 'src/ios/AgentWidget/AgentWidgetBundle.swift').read_text()
        self.assertIn('#available(iOSApplicationExtension 16.1, *)', entry)
        self.assertIn('AgentLiveActivityWidget()', entry)

    def test_actual_project_widget_debug_and_release_floor_is_16(self):
        path = ROOT / 'tools/apelin-preflight.py'
        spec = importlib.util.spec_from_file_location('activity_project', path)
        module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
        for mode in ('Debug', 'Release'):
            p = module.Project(ROOT / 'src/ios/Minis.xcodeproj/project.pbxproj')
            records = p.inventory('AgentWidgetExtension', mode)
            self.assertEqual(len(records), 1)
            self.assertEqual(records[0]['settings']['IPHONEOS_DEPLOYMENT_TARGET'], '16.0')
            self.assertEqual(len(records[0]['sources']), 4)

MODEL_BASELINE_SHA256 = '0cba5e44311956da1e03342b02eb48dbd33e1b29e15e4b3132985e959ac16e69'
WIDGET_BASELINE_SHA256 = '3e1c7c93eca08ee9aec9ce6f16ef4794b984d857df09edaa66d12c4c16dad47e'

if __name__ == '__main__':
    unittest.main()
