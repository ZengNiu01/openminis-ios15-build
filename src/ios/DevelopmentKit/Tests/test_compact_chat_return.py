"""Source guards for the SwiftUI wiring. Motion behavior: ChatStowMotionTests.swift."""
import unittest
from pathlib import Path

IOS = Path(__file__).resolve().parents[2]


def source(name):
    return '\n'.join(line for line in (IOS / name).read_text().splitlines()
                     if not line.lstrip().startswith('//'))


CONTAINER = source('DevelopmentKit/CompactChatStowContainer.swift')
LAYOUT = source('Views/ContentView/ContentView+Layout.swift')
MOTION = source('DevelopmentKit/ChatStowMotion.swift')
BAR = source('Views/Chat/AIChatView/AIChatView+InputBar.swift')
REFRESH = source('Views/ContentView/ContentView+SessionRefresh.swift')


class CompactReturn(unittest.TestCase):
    def test_button_and_swipes_share_deferred_exit(self):
        self.assertIn('let leading = CompactChatLeadingButton(', CONTAINER)
        action = CONTAINER.split('let leading = CompactChatLeadingButton(', 1)[1].split('let surface =', 1)[0]
        self.assertIn('guard currentRoute() == route', action)
        self.assertIn('if dockEnabled', action)
        self.assertIn('state.toggle(for: route)', action)
        self.assertIn('exitToFullList(route: route)', action)
        self.assertNotIn('DispatchQueue', action)
        self.assertNotIn('navigationPath', action)
        self.assertEqual(CONTAINER.count('exitToFullList(route: route)'), 3)
        body = CONTAINER.split('private func exitToFullList')[1]
        self.assertIn('state.beginExit(', body)
        self.assertLess(body.index('DispatchQueue.main.async'), body.index('state.beginExit('))
        self.assertIn('guard dx > 90, abs(dy) < abs(dx) * 0.75', CONTAINER)

    def test_no_synthetic_dock_or_interpolated_list_width(self):
        self.assertNotIn('docked || exiting', CONTAINER)
        self.assertNotIn('reveal >', CONTAINER)
        self.assertIn('chatSurface(route: route, docked: docked', CONTAINER)
        self.assertIn('.animation(nil, value: collapsed)', CONTAINER)
        self.assertIn('.allowsHitTesting(!exiting)', CONTAINER)
        self.assertIn('lhs.dockEnabled == rhs.dockEnabled', CONTAINER)

    def test_completion_not_a_second_animation(self):
        self.assertNotIn('exitDuration +', CONTAINER)
        self.assertIn('completionCriteria: .removed', CONTAINER)
        self.assertIn('if #unavailable(iOS 17.0)', CONTAINER)
        self.assertIn('guard animatableData == 1, let ticket', CONTAINER)
        self.assertIn('if reduceMotion', CONTAINER)
        pop = LAYOUT.split('private func returnFromCompactChat')[1].split('private var detailView')[0]
        self.assertNotIn('withAnimation', pop)
        self.assertIn('disablesAnimations = true', pop)
        self.assertIn('navigationPath.removeLast()', pop)

    def test_delayed_completion_checks_identity_and_live_route(self):
        self.assertIn('guard state.motion.exit == ticket', CONTAINER)
        self.assertIn('if currentRoute() == ticket.route', CONTAINER)
        self.assertIn('guard compactChatRouteID == expectedRoute', LAYOUT)
        self.assertIn('let id = UUID()', MOTION)
        self.assertIn('guard exit == ticket', MOTION)
        self.assertIn('guard exit == nil, routeID == route', MOTION)

    def test_reselection_supersedes_pending_queued_and_active_exits(self):
        nav = source('Views/ContentView/ContentView+Navigation.swift')
        switch = nav.split('func switchToSession(')[1]
        self.assertIn('stowState.cancelExitForNavigation()',
                      switch.split('if compactChatRouteID == id')[0])
        cancel = CONTAINER.split('func cancelExitForNavigation()')[1].split('func resumeSurface')[0]
        self.assertNotIn('pendingExitRoute', CONTAINER)
        self.assertNotIn('exitRequestTick', CONTAINER)
        self.assertIn('exitEpoch &+= 1', cancel)
        self.assertIn('$0.cancelExitForNavigation()', cancel)
        body = CONTAINER.split('private func exitToFullList')[1]
        self.assertLess(body.index('let epoch = state.exitEpoch'), body.index('DispatchQueue.main.async'))
        self.assertLess(body.index('DispatchQueue.main.async'), body.index('guard state.exitEpoch == epoch'))
        self.assertLess(body.index('guard state.exitEpoch == epoch'), body.index('state.beginExit('))
        motion = MOTION.split('func cancelExitForNavigation()')[1].split('func finishExit')[0]
        self.assertIn('settle(position)', motion)

    def test_leading_is_inside_destination_not_clear_toolbar_background(self):
        host = source('Views/Chat/AIChatView/Toolbar/ChatToolbarHost.swift')
        page = source('Views/Chat/AIChatView/AIChatView.swift')
        stack = LAYOUT.split('chat: {', 1)[1].split('.id(id)', 1)[0]
        self.assertIn('compactChatContent(id: id, docked: docked)', stack)
        self.assertIn('ToolbarItem(placement: .navigationBarLeading) { leading }', stack)
        self.assertNotIn('navigationBarLeading', host)
        self.assertNotIn('requestExitToFullList', page)
        self.assertIn('minWidth: 44, minHeight: 44', CONTAINER)
        self.assertIn('"chevron.left"', CONTAINER)

    def test_child_return_preserves_current_exit_and_reconciles_route(self):
        self.assertIn('.onAppear { resumeSurface() }', CONTAINER)
        self.assertIn('guard currentRoute() == routeID', CONTAINER)
        self.assertIn('drag.token != interrupted', CONTAINER)
        self.assertIn('mutating func resumeSurface', MOTION)
        body = MOTION.split('mutating func resumeSurface', 1)[1].split('mutating func reset', 1)[0]
        self.assertLess(body.index('if let exit, exit.route == route { return }'), body.index('settle('))
        self.assertIn('routeID = route', body)
        self.assertNotIn('resetToFullScreen()', body)

    def test_cancelled_swipe_and_noninteractive_exit_marker(self):
        swipe = CONTAINER.split('private func backToListGesture', 1)[1].split('private func dragGesture', 1)[0]
        self.assertIn('.updating($gestureActive)', swipe)
        self.assertIn('guard !dockEnabled, !suppressCurrentDrag', swipe)
        self.assertLess(swipe.index('.onEnded'), swipe.index('exitToFullList('))
        self.assertIn('state.cancelDrag(for: route, token: token)', CONTAINER)
        marker = CONTAINER.split('StowExitMarker(animatableData:', 1)[1].split('.background', 1)[0]
        self.assertIn('.allowsHitTesting(false)', marker)

    def test_notice_and_draft_alias_share_selection_cancellation(self):
        nav = source('Views/ContentView/ContentView+Navigation.swift')
        notice = nav.split('func openNoticeTarget(', 1)[1].split('private func selectProject', 1)[0]
        self.assertIn('switchToSession(draft)', notice)
        self.assertIn('switchToSession(id)', notice)
        self.assertNotIn('returnFromCompactChat', notice)
        self.assertIn('guard currentRoute() == route, state.motion.exit == nil', CONTAINER)

    def test_skip_geometry_before_window_or_state_work(self):
        callback = BAR.split('} action: { sample in')[1]
        self.assertIn('stowState?.motion.exit?.route == route', callback)
        self.assertLess(callback.index('motion.exit'), callback.index('inputBarWindowBounds()'))
        self.assertLess(callback.index('newH == latestInputBarFrameH'), callback.index('inputBarGeometryTick &+='))
        self.assertIn('motion.drag?.horizontal == true', callback)
        self.assertIn('guard sample.generation == inputBarGeometryGeneration', callback)

    def test_refresh_gates_before_read_and_before_publication(self):
        before, after = REFRESH.split('await ChatStore.shared.listSessions()')
        self.assertIn('stowState.motion.exit', before)
        self.assertIn('stowState.motion.exit', after.split('sessions =')[0])
        self.assertIn('scheduleOutgoingPreviewRefresh()', after.split('sessions =')[0])
        self.assertIn('if ChatScrollActivity.isMoving', before)

    def test_only_ui_updates_pause_and_resume_is_bounded(self):
        self.assertIn('private func suspendCompactExitUI', LAYOUT)
        pause = LAYOUT.split('private func suspendCompactExitUI')[1].split('private func returnFromCompactChat')[0]
        self.assertIn('vm.setSuspendedForTransition(true)', pause)
        self.assertIn('asyncAfter', pause)
        self.assertIn('vm?.setSuspendedForTransition(false)', pause)
        self.assertNotIn('cancel()', pause)


if __name__ == '__main__':
    unittest.main()
