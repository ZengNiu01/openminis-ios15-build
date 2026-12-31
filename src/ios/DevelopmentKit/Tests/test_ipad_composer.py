"""iPad composer source checks; execute extracted Swift sizing logic when available."""
from pathlib import Path
import shutil
import subprocess
import unittest

CHAT = Path(__file__).resolve().parents[2] / 'Views/Chat/AIChatView'
PAGE = (CHAT / 'AIChatView.swift').read_text()
CONTROLS = (CHAT / 'AIChatView+ComposerControls.swift').read_text()


class ComposerViewportTests(unittest.TestCase):
    def test_measures_message_pane_only_on_pad(self):
        self.assertIn('if composerResizeEnabled {', PAGE)
        self.assertIn('messagesArea.minisOnGeometryChange(for: ComposerViewport.self)', PAGE)
        self.assertIn('height: proxy.size.height', PAGE)
        self.assertIn('sample.height.isFinite, sample.height > 0', PAGE)
        self.assertIn('measuredMessagesArea\n                .overlay(alignment: .bottom)', PAGE)

    def test_saved_size_and_preview_have_one_reference(self):
        self.assertIn('composerPaneHeight - max(0, floatingBarHeight)', PAGE)
        self.assertIn('composerReferenceHeight * 0.5', PAGE)
        self.assertIn('currentComposerHeight + composerDragOffset', PAGE)
        self.assertIn('currentComposerHeight - value.translation.height', CONTROLS)
        self.assertIn('Double(height / composerReferenceHeight)', CONTROLS)
        self.assertNotIn('UIScreen.main.bounds.height', CONTROLS)

    def test_cancel_drops_drag_without_committing(self):
        self.assertIn('@GestureState var composerDragOffset', PAGE)
        self.assertIn('.updating($composerDragOffset)', CONTROLS)
        self.assertIn('coordinateSpace: .global', CONTROLS)
        self.assertNotIn('composerDragOffset =', CONTROLS)
        drag = CONTROLS.split('.updating($composerDragOffset)', 1)[1]
        self.assertNotIn('persistComposerHeight', drag.split('.onEnded', 1)[0])

    def test_unchanged_natural_sizing_and_preference_key(self):
        self.assertIn('userInterfaceIdiom == .pad', PAGE)
        self.assertIn('@AppStorage("chat.composer.heightFraction")', PAGE)
        self.assertIn('guard composerResizeEnabled', PAGE)
        self.assertIn('field.fixedSize(horizontal: false, vertical: true)', CONTROLS)
        self.assertIn('maxHeightOverride: composerTextHeight', CONTROLS)

    @unittest.skipUnless(shutil.which('swift'), 'Swift interpreter not available')
    def test_actual_height_properties(self):
        start = PAGE.index('    var composerReferenceHeight:')
        end = PAGE.index('    /// The composer\'s natural cap', start)
        source = """import Foundation
struct Sample {
    var composerPaneHeight: CGFloat = 1000
    var floatingBarHeight: CGFloat = 40
    var composerHeightFraction: Double = 0
    var composerDragOffset: CGFloat = 0
    var composerResizeEnabled = true
    static var composerDefaultHeight: CGFloat { 120 }
""" + PAGE[start:end] + """
}
var v = Sample()
precondition(v.composerTextHeight == nil)
v.composerHeightFraction = 0.5
precondition(v.composerTextHeight == 480)
v.composerPaneHeight = 440
precondition(v.composerTextHeight == 200)
v.composerHeightFraction = 0.15
v.composerDragOffset = 30
precondition(v.composerTextHeight == 150)
v.composerDragOffset = 0
precondition(v.composerTextHeight == 120)
v.composerPaneHeight = 0
precondition(v.composerReferenceHeight == 240)
v.composerResizeEnabled = false
precondition(v.composerTextHeight == nil)
"""
        subprocess.run(['swift', '-'], input=source, text=True, check=True, timeout=60)


if __name__ == '__main__':
    unittest.main()
