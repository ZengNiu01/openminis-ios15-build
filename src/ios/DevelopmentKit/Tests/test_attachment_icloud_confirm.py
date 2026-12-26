"""iCloud 文件选择：确认按钮必须真正回调 delegate。"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[4]
SRC = (ROOT / 'src/ios/Views/Chat/AIChatView/DocumentPickerAsCopy.swift').read_text(encoding='utf-8')
VIEW = (ROOT / 'src/ios/Views/Chat/AIChatView/AIChatView.swift').read_text(encoding='utf-8')
MENU = (ROOT / 'src/ios/Views/Chat/AIChatView/AIChatView+ComposerControls.swift').read_text(encoding='utf-8')
TOOLIO = (ROOT / 'src/ios/Agent/Chat/FileToolIO.swift').read_text(encoding='utf-8')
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

    def test_compat_mode_is_the_fallback(self):
        self.assertIn('asCopy: Bool = true', SRC)
        self.assertIn('asCopy: asCopy)', SRC)
        self.assertIn('enum DocumentPickerCompatStore', SRC)
        self.assertIn('static func noteDismissWithoutPick() -> Bool', SRC)
        self.assertIn('guard misses >= 2, !enabled else { return false }', SRC)
        self.assertIn('DocumentPickerCompatStore.enabled', VIEW)
        self.assertIn('asCopy: !useCompat', VIEW)

    def test_compat_import_uses_the_provider_url(self):
        # asCopy:false 交回的是 provider 的原始 URL，导入必须能读它。
        self.assertIn('startAccessingSecurityScopedResource()', (ROOT / 'src/ios/Agent/Chat/AIChatViewModel+Attachments.swift').read_text(encoding='utf-8'))
        self.assertIn('static func directLocalRead', TOOLIO)
        self.assertIn('coordinatedRead(url, cancellation: cancellation)', TOOLIO)

    def test_menu_offers_compat_pick(self):
        self.assertEqual(MENU.count('presentDocumentPicker(compat: true)'), 2)
        self.assertIn('Add File (iCloud Compatible)', MENU)

    def test_version_bumped(self):
        self.assertRegex(YAML, r'CLOUD_PACKAGE_VERSION: "1\.15\.\d+"')


if __name__ == '__main__':
    unittest.main()
