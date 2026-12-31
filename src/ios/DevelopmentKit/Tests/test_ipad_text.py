"""Chat text sizing contracts; run with python3 -B test_ipad_text.py.

Source checks plus a deterministic wrapping counterexample, not a UIKit run.
"""
import unittest
from pathlib import Path


CHAT = Path(__file__).resolve().parents[2] / 'Views/Chat'
BRIDGE = CHAT / 'Markdown/Bridge'
TEXT_KIT = CHAT / 'Markdown/TextKit'


def source(path):
    return '\n'.join(line for line in path.read_text(encoding='utf-8').splitlines()
                     if not line.lstrip().startswith('//'))


SIZING = source(BRIDGE / 'SelectableMarkdownView+Sizing.swift')
COORD = source(BRIDGE / 'SelectableMarkdownView+Coordinator.swift')
UPDATE = source(BRIDGE / 'SelectableMarkdownView.swift')
CELL = source(TEXT_KIT / 'SelectableMarkdownTextView+CellSizing.swift')
LAYOUT = source(TEXT_KIT / 'SelectableMarkdownTextView+Layout.swift')
TEXT = source(TEXT_KIT / 'SelectableMarkdownTextView.swift')


class ChatTextSizing(unittest.TestCase):
    def test_active_bridge_and_interactions(self):
        block = source(CHAT / 'AssistantBlockView.swift')
        self.assertIn('SelectableMarkdownView(', block)
        self.assertIn('.fixedSize(horizontal: false, vertical: true)', block)
        self.assertIn('onSpeakText: onSpeakText', block)
        self.assertIn('isSelectable = true', TEXT)
        self.assertIn('textContainer.lineBreakMode = .byWordWrapping', TEXT)
        self.assertIn('widthTracksTextView = true', TEXT)
        self.assertIn('override func copy(', TEXT + source(TEXT_KIT / 'SelectableMarkdownTextView+EditMenu.swift'))
        self.assertIn('TableAttachment.nonRenderWidthMeasureDepth += 1', SIZING)
        self.assertIn('TableAttachment.nonRenderWidthMeasureDepth -= 1', SIZING)
        self.assertIn('codeScroll.contentSize.width', TEXT)
        self.assertIn('ctFramesetterHeight(for: pending, width: width)', SIZING)
        self.assertIn('textHeight + inset', SIZING)

    def test_unresolved_probes_do_not_claim_a_screen(self):
        fit = SIZING.split('func sizeThatFits(', 1)[1]
        self.assertFalse('UIScreen' in fit)
        self.assertTrue('proposal.width ?? renderWidthNow' in fit)
        self.assertLess(fit.index('width.isFinite'), fit.index('cachedSizes['))
        self.assertLess(fit.index('guard width > 1'), fit.index('ctFramesetterHeight('))
        self.assertIn('proposal.width == nil ? nil : .zero', fit)

    def test_two_nearby_widths_can_differ_by_an_entire_line(self):
        # 80 fixed 16pt glyphs, no paragraph break: exactly two lines at
        # 640pt; at 639.75pt the final two glyphs wrap onto a third line.
        def line_count(width):
            per_line = int(width // 16)
            return (80 + per_line - 1) // per_line
        self.assertEqual([line_count(w) for w in (640, 639.75, 639, 638)], [2, 3, 3, 3])
        self.assertFalse('nearestHeight' in SIZING)
        self.assertIn('var cachedSizes: [CGFloat: CGFloat]', COORD)
        self.assertIn('let widthKey = width', SIZING)
        self.assertIn('coord.cachedSizes[measureWidth] = newHeight', CELL)
        self.assertIn('measureWidth == lastSizedWidth', CELL)

    def test_legacy_intrinsic_and_rotation_use_live_bounds(self):
        self.assertTrue('override var intrinsicContentSize: CGSize' in TEXT)
        self.assertIn('UIView.noIntrinsicMetric', TEXT)
        self.assertIn('bounds.width - textContainerInset.left - textContainerInset.right', LAYOUT)
        self.assertIn('widthDelta >= 0.5', LAYOUT)
        self.assertIn('textContainer.size.height = CGFloat.greatestFiniteMagnitude', LAYOUT)
        self.assertIn('invalidateIntrinsicContentSize()', LAYOUT)
        self.assertIn('invalidateCellSizeIfNeeded()', LAYOUT)

    def test_async_attachment_refresh_drops_placeholder_height(self):
        refresh = source(TEXT_KIT / 'SelectableMarkdownTextView+AttachmentViews.swift')
        self.assertFalse('cachedSizeMarkdownCount' in refresh)
        cleared = refresh.index('coord.cachedSizes.removeAll(keepingCapacity: true)')
        remeasure = refresh.index('invalidateCellSizeIfNeeded()', cleared)
        self.assertIn('lastSizedStorageLen = -1', refresh[cleared:remeasure])
        self.assertIn('layout.invalidateMemo(forKey:', refresh[:cleared])

    def test_probes_cannot_overwrite_committed_height(self):
        # The detached measuring text view normally has zero bounds, even
        # when SwiftUI is probing the wall-to-wall width of an existing cell.
        self.assertFalse('let renderW = measuringTextView.bounds.width' in SIZING)
        self.assertIn('renderWidthNow == width', SIZING)
        self.assertIn('uiView.lastComputedHeight <= 0', SIZING)
        writes = [line for line in SIZING.splitlines() if 'uiView.lastComputedHeight =' in line]
        self.assertTrue(writes and all('if canSeedHeight' in line for line in writes))
        self.assertIn('deferredCorrectionPending', CELL)

    def test_same_length_replacement_and_finalization(self):
        self.assertTrue('uiView.rawMarkdown != markdown' in SIZING)
        self.assertIn('cachedSizeMarkdown != markdown', COORD)
        self.assertIn('cachedSizeFont != fontSize', COORD)
        self.assertIn('cachedSizeFinalized != finalized', COORD)
        self.assertLess(SIZING.index('prepareSizeCache('), SIZING.index('cachedSizes['))
        self.assertIn('prepareSizeCache(for: rawMarkdown', CELL)
        self.assertIn('finalized != context.coordinator.lastFinalized', UPDATE)
        self.assertIn('hasher.combine(finalized)', UPDATE)
        self.assertIn('textView.lastSizedStorageLen = -1', UPDATE)


if __name__ == '__main__':
    unittest.main()
