"""Swipe routing contracts. Swift interpreter checks thresholds when available."""
from pathlib import Path
import shutil
import subprocess
import unittest

IOS = Path(__file__).resolve().parents[2]


def code(name):
    return '\n'.join(line for line in (IOS / name).read_text().splitlines()
                     if not line.lstrip().startswith('//'))


SPLIT = code('DevelopmentKit/MinisLegacySplitView.swift')
COMPACT = code('DevelopmentKit/CompactChatStowContainer.swift')
NAV = code('Views/ContentView/ContentView+Navigation.swift')


class IPadSidebarSwipe(unittest.TestCase):
    def test_system_hide_then_same_show_request(self):
        # .all -> system hides primary (binding remains .all) -> .all again.
        self.assertNotIn('guard controller.desired != visibility', SPLIT)
        self.assertIn('let hidden = split.displayMode == .secondaryOnly', SPLIT)
        self.assertIn('guard hidden == reveal', SPLIT)
        self.assertIn('if split.preferredDisplayMode == mode', SPLIT)
        self.assertIn('split.show(.primary)', SPLIT)
        self.assertIn('split.hide(.primary)', SPLIT)
        self.assertIn('SwiftUI.NavigationSplitView(columnVisibility:', SPLIT)
        self.assertIn('withAnimation { visibility.wrappedValue = target }', SPLIT)
        self.assertNotIn('split.delegate =', SPLIT)

    def test_detail_scope_and_cancelled_interactions(self):
        self.assertIn('detail.background(SplitSidebarSwipe(', SPLIT)
        self.assertIn('UIDevice.current.userInterfaceIdiom == .pad', SPLIT)
        self.assertIn('sender.state == .ended', SPLIT)
        self.assertIn('transitionCoordinator?.isInteractive != true', SPLIT)
        self.assertIn('isCollapsed != true', SPLIT)
        self.assertIn('pan.view !== host', SPLIT)
        self.assertIn('pan.view?.removeGestureRecognizer(pan)', SPLIT)
        self.assertIn('pan.cancelsTouchesInView = false', SPLIT)
        self.assertIn('shouldRecognizeSimultaneouslyWith', SPLIT)
        self.assertNotIn('detail.simultaneousGesture', SPLIT)

    def test_scroll_ownership_and_child_navigation(self):
        self.assertIn('allowsChatSidebarSwipe(from: touch.view)', SPLIT)
        self.assertIn('scroll.alwaysBounceHorizontal', SPLIT)
        self.assertIn('scroll.contentSize.width', SPLIT)
        self.assertNotIn('scroll.contentOffset.x', SPLIT)
        self.assertIn('nav.viewControllers.count <= 1', SPLIT)
        self.assertIn('text.isEditable', SPLIT)
        self.assertIn('guard UIDevice.current.userInterfaceIdiom == .pad else { return }', COMPACT)
        self.assertIn('allowsChatSidebarSwipe(from: hit)', COMPACT)
        self.assertEqual(COMPACT.count('swipeOrigin.begin(at: value.startLocation)'), 2)
        self.assertEqual(COMPACT.count('swipeOrigin.allowed'), 3)
        self.assertIn('state.cancelDrag(for: route, token: token)', COMPACT)
        self.assertIn('guard state.exitEpoch == epoch', COMPACT)

    def test_swap_either_main_queue_order_and_reselection(self):
        swap = NAV.split('func autoExpandAfterDockedSwap(', 1)[1].split('func expandDockedChat(', 1)[0]
        self.assertIn('compactChatRouteID == id', swap)
        self.assertIn('stowState.exitEpoch == epoch', swap)
        self.assertIn('stowState.motion.drag == nil', swap)
        self.assertIn('stowState.motion.exit == nil', swap)
        self.assertLess(swap.index('stowState.activateKeepingPosition(id)'), swap.index('expandDockedChat(id)'))
        observer = COMPACT.split('if isSwap {', 1)[1].split('} else {', 1)[0]
        self.assertLess(observer.index('guard state.motion.routeID != route'),
                        observer.index('state.activateKeepingPosition(route)'))
        same = NAV.split('if compactChatRouteID == id {', 1)[1].split('return', 1)[0]
        self.assertIn('expandDockedChat(id)', same)
        self.assertIn('autoExpandAfterDockedSwap(id)', same)

    @unittest.skipUnless(shutil.which('swift'), 'Swift interpreter unavailable')
    def test_production_distance_direction_and_flick(self):
        header = next(line for line in SPLIT.splitlines() if line.startswith('enum MinisSplitVisibility '))
        logic = SPLIT[SPLIT.index('enum SidebarSwipeIntent '):].split('\n}', 1)[0] + '\n}'
        cases = """
        let samples: [(CGFloat, CGFloat, CGFloat, MinisSplitVisibility?)] = [
            (100, 2, 0, .all), (-90, 10, 0, .detailOnly), (42, 2, 550, .all),
            (42, 2, -550, nil), (42, 2, 0, nil), (35, 0, 900, nil),
            (-36, 1, -480, .detailOnly), (72, 36, 500, nil), (78, 120, 500, nil),
            (.nan, 4, 0, nil), (.infinity, 0, 100, nil)
        ]
        for _ in 0..<5 {
            for (x, y, v, expected) in samples {
                precondition(SidebarSwipeIntent.target(x: x, y: y, velocityX: v) == expected)
            }
        }
        """
        subprocess.run(['swift', '-'], input='import Foundation\n' + header + '\n' + logic + '\n' + cases,
                       text=True, timeout=60, check=True)


if __name__ == '__main__':
    unittest.main()
