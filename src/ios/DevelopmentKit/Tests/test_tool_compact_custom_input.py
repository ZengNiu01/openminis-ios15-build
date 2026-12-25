"""自定义轮数输入框：输入过程中不得夹下界（否则「8」立刻变「50」）。"""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[4]
MODE = (ROOT / 'src/ios/Agent/Chat/ToolCountAutomationMode.swift').read_text(encoding='utf-8')
SHEET = (ROOT / 'src/ios/Agent/Chat/AIChatViewModel+ToolCountCompaction.swift').read_text(encoding='utf-8')


def block(source, start_marker, end_marker):
    start = source.index(start_marker)
    return source[start:source.index(end_marker, start)]


class CustomTurnInputTests(unittest.TestCase):
    def test_live_typing_does_not_clamp_to_lower_bound(self):
        sanitize = block(SHEET, 'private func sanitize(_ text: String) {', '\n    /// 失焦与「完成」共用')
        self.assertIn('ToolCountAutomationMode.inputDigits(text)', sanitize)
        self.assertNotIn('lowerBound', sanitize)
        self.assertIn('customRange.contains(value) else { return }', sanitize)

    def test_range_is_committed_on_blur_and_done(self):
        commit = block(SHEET, 'private func commitCustomText() {', '\n    /// 点这一行')
        self.assertIn('committedCustomValue(customText)', commit)
        self.assertIn('Button("完成") { commitCustomText(); dismiss() }', SHEET)
        self.assertEqual(SHEET.count('commitCustomText()'), 3)

    def test_two_digit_entry_survives_typing(self):
        frontend = os.environ.get('SWIFT_FRONTEND')
        swift = [frontend, '-interpret'] if frontend else [shutil.which('swift')]
        if not swift[0]:
            self.skipTest('install Swift or specify SWIFT_FRONTEND')
        range_line = re.search(r'static let customRange = [0-9.]+', MODE).group(0)
        default_line = re.search(r'static let customDefault = [0-9]+', MODE).group(0)
        digits_fn = block(MODE, 'static func inputDigits(_ text: String) -> String {', '\n    }') + '\n    }'
        value_fn = block(MODE, 'static func committedCustomValue(_ text: String) -> Int {', '\n    }') + '\n    }'
        script = 'import Foundation\nenum Probe {\n    ' + range_line + '\n    ' + default_line + '\n    ' + digits_fn + '\n    ' + value_fn + '\n}\n' + '''
precondition(Probe.inputDigits("8") == "8")
precondition(Probe.inputDigits("85") == "85")
precondition(Probe.inputDigits("8a5") == "85")
precondition(Probe.inputDigits("1234") == "123")
precondition(Probe.inputDigits("") == "")
precondition(Probe.committedCustomValue("8") == 50)
precondition(Probe.committedCustomValue("50") == 50)
precondition(Probe.committedCustomValue("85") == 85)
precondition(Probe.committedCustomValue("999") == 999)
precondition(Probe.committedCustomValue("") == 85)
// Typing 8 then 5 must reach 85, never stop at 50.
var typed = ""
for ch in "85" { typed = Probe.inputDigits(typed + String(ch)) }
precondition(typed == "85")
precondition(Probe.committedCustomValue(typed) == 85)
'''
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'CustomTurnInput.swift'
            path.write_text(script, encoding='utf-8')
            subprocess.run([*swift, str(path)], check=True, timeout=60)


if __name__ == '__main__':
    unittest.main()
