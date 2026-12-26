"""iCloud 文件选择：确认按钮必须真正回调 delegate。"""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[4]
SRC = (ROOT / 'src/ios/Views/Chat/AIChatView/DocumentPickerAsCopy.swift').read_text(encoding='utf-8')
YAML = (ROOT / 'codemagic.yaml').read_text(encoding='utf-8')


class PickerICloudTests(unittest.TestCase):
    def test_picker_is_not_forced_fullscreen(self):
        self.assertNotIn('modalPresentationStyle = .fullScreen', SRC)
        self.assertIn('picker.modalPresentationStyle = .automatic', SRC)

    def test_coordinator_outlives_the_pick_callback(self):
        body = SRC[SRC.index('didPickDocumentsAt'):]
        body = body[:body.index('func abort')]
        self.assertIn('DocumentPickerPresenter.release(after: controller)', body)
        self.assertNotIn('DocumentPickerPresenter.release()', body)
        self.assertIn('static func release(after controller: UIViewController)', SRC)
        self.assertIn('transitionCoordinator', SRC)

    def test_dismiss_without_pick_reports_cancel(self):
        self.assertIn('[Picker] dismissed without a pick', SRC)
        self.assertIn('coord.abort()', SRC)
        self.assertNotIn('UIAdaptivePresentationControllerDelegate', SRC)

    def test_presentation_failure_is_logged(self):
        self.assertIn('[Picker] modal landed', SRC)
        self.assertIn('[Picker] modal did not land', SRC)

    def test_version_bumped(self):
        self.assertIn('CLOUD_PACKAGE_VERSION: "1.15.78"', YAML)


if __name__ == '__main__':
    unittest.main()
