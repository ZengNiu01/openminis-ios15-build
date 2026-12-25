"""Named native output: chat and manual principals share one rule.

Static audit plus a real Swift run of the published-location helper.
"""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[4]
HOST = (ROOT / 'src/ios/DevelopmentKit/DevelopmentNativeExecution.swift').read_text(encoding='utf-8')
DAEMON = (ROOT / 'DevKit/Apelin/Apelind/Session/Agent/NativeExecution.swift').read_text(encoding='utf-8')
OPS = (ROOT / 'src/ios/DevelopmentKit/DevelopmentOperations.swift').read_text(encoding='utf-8')
INPUT = (ROOT / 'src/ios/DevelopmentKit/DevelopmentNativeInput.swift').read_text(encoding='utf-8')


class NamedOutputTests(unittest.TestCase):
    def test_neither_layer_refuses_manual(self):
        self.assertNotIn('sid != "manual"', HOST)
        self.assertNotIn('sid != "manual"', DAEMON)
        self.assertIn('if value == "manual" { return value }', DAEMON)

    def test_manual_lands_in_the_shared_area(self):
        self.assertIn('AIChatViewModel.minisSharedPersistentDir.appendingPathComponent(target', HOST)
        self.assertIn('"/var/minis/shared/\\(target)/\\(name)"', HOST)
        self.assertIn('"minis://shared/\\(target)/"', HOST)
        # The chat branch must keep its own per-session bucket.
        self.assertIn('MinisFsRouter.shared.hostURL(forGuest: "/var/minis/\\(target)", sid: sid)', HOST)

    def test_limits_and_notes_agree(self):
        self.assertIn('maxOutputBytes: off_t = 200 * 1024 * 1024', HOST)
        self.assertIn('最多200MiB', OPS)
        self.assertNotIn('最多50MiB', OPS)
        self.assertIn('开发中心手动操作同样支持', OPS)

    def test_named_output_stays_a_closed_whitelist(self):
        self.assertIn('"asRoot", "input", "outputName", "outputTarget"]', INPUT)
        self.assertIn('["attachments", "workspace"].contains(target)', HOST)
        self.assertIn('validBasename(outputName)', HOST)
        self.assertIn('run.outputName.map(Self.validOutputName) == true', DAEMON)
        self.assertIn('outputName与outputTarget必须同时提供。', HOST)

    def test_swift_location_helper(self):
        start = HOST.index('    enum NativeOutputLocation {')
        end = HOST.index('    private static func outputRoot(')
        helper = HOST[start:end]
        frontend = os.environ.get('SWIFT_FRONTEND')
        swift = [frontend, '-interpret'] if frontend else [shutil.which('swift')]
        if not swift[0]:
            self.skipTest('install Swift or specify SWIFT_FRONTEND')
        script = 'import Foundation\n' + helper + '''
let name = "曾牛分屏-6.9.2-隐根-arm64e.deb"
precondition(NativeOutputLocation.guestPath(sid: "manual", target: "attachments", name: name)
             == "/var/minis/shared/attachments/" + name)
precondition(NativeOutputLocation.guestPath(sid: "manual", target: "workspace", name: "out.tar")
             == "/var/minis/shared/workspace/out.tar")
let sid = "7B1E5C2B-9F3D-4E8A-9B6C-1D2E3F4A5B6C"
precondition(NativeOutputLocation.guestPath(sid: sid, target: "attachments", name: "a.deb")
             == "/var/minis/attachments/a.deb")
precondition(NativeOutputLocation.minisURL(sid: "manual", target: "attachments", name: "out.deb")
             == "minis://shared/attachments/out.deb")
precondition(NativeOutputLocation.minisURL(sid: sid, target: "workspace", name: "out.zip")
             == "minis://workspace/out.zip")
precondition(NativeOutputLocation.minisURL(sid: "manual", target: "attachments", name: name)
             == "minis://shared/attachments/" + name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!)
'''
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'NamedOutput.swift'
            path.write_text(script, encoding='utf-8')
            subprocess.run([*swift, str(path)], check=True, timeout=60)


if __name__ == '__main__':
    unittest.main()
