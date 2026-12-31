"""Source contracts and list scenarios. No simulator or Swift invocation."""
from pathlib import Path
import re
import unittest

BASE = Path(__file__).resolve().parents[2] / 'Agent/MessageList'
V3 = BASE / 'CollectionViewMessageListV3'


def swift(path):
    return '\n'.join(line.split('//', 1)[0] for line in path.read_text().splitlines())


def coordinator(section):
    return swift(V3 / 'Coordinator' / ('MessageListV3Coordinator+' + section + '.swift'))


L = swift(BASE / 'MessageListLayout.swift')
I = swift(BASE / 'MessageListInfrastructure.swift')
V = swift(V3 / 'CollectionViewMessageListV3.swift')
A = swift(V3 / 'Cells/BridgedAssistantBlockV3.swift')
C = coordinator('CellConfiguration')
B = coordinator('Bindings')
S = coordinator('Snapshot')
H = coordinator('HeightEstimation')


class ListSource(unittest.TestCase):
    def test_body_and_clock(self):
        # First display and precomputation use full TextKit heights; the
        # estimate already includes the outer padding, not the clock.
        self.assertRegex(A, r'replyClockHeight: CGFloat = 18\b')
        self.assertIn('textChromeHeight: CGFloat = 2 * 2 + replyClockHeight', A)
        self.assertIn('return height + BridgedAssistantBlockV3.textChromeHeight', C)
        self.assertIn('setPrecalcHeight(height + BridgedAssistantBlockV3.textChromeHeight', S)
        self.assertIn('estimate.height(of: content) + BridgedAssistantBlockV3.replyClockHeight', H)
        self.assertIn('min(width, maxContentWidth + 32)', H)

    def test_growth_after_tool_same_item(self):
        self.assertIn('onChange(of: proxy.size)', A)
        self.assertIn('vertical: block.kind == .text', A)
        self.assertIn('onTextSize: reportTextSize', C)
        for check in ('cell.configGeneration == generation', 'self.maxContentWidth == width',
                      'itemIdentifier(for: path) == item', 'self.itemToIndex[item] == path.item'):
            self.assertLess(C.index(check), C.index('layout.acceptTextHeight'))
        self.assertIn('ctx.invalidateItems(at: following)', L)
        row = L.split('func acceptTextHeight', 1)[1].split('func setCachedHeight', 1)[0]
        self.assertIn('context.invalidateItems(at: [path] + following)', row)
        self.assertIn('deferSelfSizing && height < old', row)
        self.assertNotRegex(row, r'applySnapshot|reloadData|invalidateLayout\(\)|scrollToBottom')
        for gate in ('isAutoScrollPinning', '!cv.isTracking', '!cv.isDecelerating',
                     '!suppressContentOffsetAdjustment', 'StreamGrowthPin.offsetAdjustment'):
            self.assertIn(gate, row)

    def test_turn_end_and_unchanged_ids(self):
        self.assertIn('self.applySnapshot(messages: vm.messages, caller: "stream-finished")', B)
        self.assertIn('self.vm === vm, !vm.isProcessing, !vm.isLoadingSession', B)
        self.assertIn('!finishingRanges.isEmpty', S)
        self.assertLess(S.index('let finishingRanges'), S.index('streamingCellRanges = []'))
        self.assertLess(S.index('refreshRows.insert(item)'), S.index('if newItems == previousSnapshotIds'))
        self.assertIn('snap.reconfigureItems(Array(refreshRows).filter', S)
        self.assertIn('Array(refreshRows).filter { oldSet.contains', S)

    def test_deferred_size_follows_item_not_index(self):
        section = L.split('func updateCacheForSnapshot', 1)[1].split('func invalidateHeight', 1)[0]
        for cache, dest in [('deferredHeights', 'newDeferred'), ('contentKeyByIndex', 'newKeys')]:
            self.assertIn(f'{dest}[newIndex] = {cache}[oldIndex]', section)
            self.assertIn(f'{cache} = {dest}', section)
        self.assertIn('deferredHeights.removeValue(forKey: index)\n        heightCache[index] = newHeight', L)
        self.assertIn('self.deferredHeights.removeAll()', L)

    def test_width_change_cancel_and_same_width_cap(self):
        self.assertIn('observeContainerWidth(bounds.width)', I)
        self.assertIn('targetWidth != lastObservedWidth', L)
        self.assertIn('token == self.widthPurgeToken', L)
        self.assertNotIn('abs(targetWidth - lastSettledWidth)', L)
        self.assertIn('if coord.maxContentWidth != maxContentWidth', V)
        self.assertIn('limitChanged: true', V)
        self.assertLess(V.index('context.coordinator.maxContentWidth'), V.index('context.coordinator.attach'))
        self.assertIn('needsColumnReconfigure', S)
        self.assertIn('entry.width == width', L)
        self.assertNotIn('Int(width.rounded())', L.split('private static func key(_ stable:', 1)[1].split('}', 1)[0])

    def test_reuse_equal_length_and_width_fallbacks(self):
        self.assertIn('block.content.hashValue', H)
        self.assertIn('signature = content.hashValue', H)
        self.assertIn('|limit:', H)
        self.assertIn('|limit:', S)
        self.assertIn('lastComputedWidth == layoutAttributes.size.width, attrs.size.width', I)
        self.assertIn('cv.bounds.width == sw, layoutAttributes.size.width == sw', I)
        clear = I.split('func clearCachedHeight()', 1)[1].split('}', 1)[0]
        reuse = I.split('override func prepareForReuse()', 1)[1].split('}', 1)[0]
        self.assertIn('seededWidth = nil', clear)
        self.assertIn('seededHeight = nil', clear)
        self.assertIn('clearCachedHeight()', reuse)
        self.assertIn('configGeneration &+= 1', reuse)


class ListScenarios(unittest.TestCase):
    def test_long_text_new_or_same_row(self):
        # Derive the actual first display offset from the Swift formula.
        seed = C.split('private func firstDisplaySeed(', 1)[1].split('private static let', 1)[0]
        extra = re.search(r'return height \+ ([^\n]+)', seed).group(1).strip()
        if extra == 'BridgedAssistantBlockV3.textChromeHeight':
            clock = int(re.search(r'replyClockHeight: CGFloat = (\d+)', A).group(1))
            extra = 2 * 2 + clock
        for body in (42, 675, 2381):
            tool_end, spacing = 92, 6
            text_start = tool_end + spacing
            footer = text_start + body + int(extra)
            self.assertGreaterEqual(footer, text_start + body + 4 + 18)

    def test_tool_fold_while_text_is_parked(self):
        # Model: a pending shrink on the text must never hit the next message.
        old = ['tool1', 'tool2', 'text', 'footer', 'next']
        new = ['fold', 'text', 'footer', 'next']
        queued = {1: 34, 2: 1100}
        if 'newDeferred[newIndex] = deferredHeights[oldIndex]' in L:
            queued = {new.index(old[i]): h for i, h in queued.items() if old[i] in new}
        self.assertEqual({new[i]: h for i, h in queued.items()}, {'text': 1100})


if __name__ == '__main__':
    unittest.main()
