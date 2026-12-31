"""Picker/deletion integration contracts; no SwiftUI or device execution."""
from pathlib import Path
import unittest

R = Path(__file__).resolve().parents[4]
D = R / 'src/ios/DevelopmentKit'

class ProjectPickerDeletion(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.views = (D / 'DevelopmentProjectsView.swift').read_text()
        cls.picker, cls.detail = cls.views.split('@MainActor struct DevelopmentProjectView:', 1)
        cls.store = (D / 'DevelopmentWorkspaceStore.swift').read_text()
        cls.delete = cls.store.split('func deleteProject(', 1)[1].split('func removeProjectLinks(', 1)[0]
        cls.nav = (D / 'DevelopmentNavigation.swift').read_text()
        cls.content = (R / 'src/ios/Views/ContentView/ContentView.swift').read_text()

    def test_picker_has_no_detail_destination(self):
        for forbidden in ['NavigationLink', 'DevelopmentProjectView(', 'info.circle', 'chevron']:
            self.assertNotIn(forbidden, self.picker)
        row = self.picker.split('ForEach(projects) { project in', 1)[1].split('.swipeActions', 1)[0]
        self.assertEqual(row.count('Button {'), 1)
        self.assertIn('.contentShape(Rectangle())', row)
        self.assertIn('.buttonStyle(.plain)', row)

    def test_swipe_and_context_menu_only_on_projects(self):
        general = self.picker.split('ForEach([', 1)[0]
        self.assertNotIn('.swipeActions', general)
        self.assertNotIn('.contextMenu', general)
        self.assertIn('.swipeActions(edge: .trailing, allowsFullSwipe: false)', self.picker)
        self.assertIn('.contextMenu {', self.picker)
        self.assertEqual(self.picker.count('projectToDelete = project'), 2)

    def test_same_project_selection_always_posts_return(self):
        select = self.store.split('func select(', 1)[1].split('/// Apelin', 1)[0]
        self.assertNotIn('guard', select)
        self.assertIn('.developmentProjectListRequested', select)
        self.assertIn('workspace.select(project.id); dismiss()', self.picker)
        handler = self.content.split('publisher(for: .developmentProjectListRequested)', 1)[1].split('.onChange(of: developmentWorkspace', 1)[0]
        for text in ['activeToolSheet = nil', 'pendingBackgroundNavigation = nil', 'pendingNewChatAfterPop = false', 'applyProjectSwitch()']:
            self.assertIn(text, handler)
        self.assertNotIn('handleNewChatRequest()', handler)
        self.assertNotIn('Date()', handler)
        reset = self.content.split('func applyProjectSwitch() {', 1)[1].split('var body:', 1)[0]
        for text in ['runningReturn = nil', 'selectedSessionId = nil', 'currentStackSessionId = nil', 'navigationPath = MinisNavigationPath()', 'dockedChatForProject(']:
            self.assertIn(text, reset)
        self.assertNotIn('handleNewChatRequest()', reset)

    def test_jump_does_not_request_a_pop(self):
        selection = self.store.split('func selectForChat(', 1)[1].split('/// Apelin', 1)[0]
        self.assertIn('selectedProjectID = projectID', selection)
        self.assertNotIn('.developmentProjectListRequested', selection)
        self.assertIn('if key == (newProject ?? "") { return }', self.content)
        navigation = (R / 'src/ios/Views/ContentView/ContentView+Navigation.swift').read_text()
        self.assertIn('developmentWorkspace.selectForChat(projectID)', navigation)
        self.assertIn('selectProjectKeepingRoute(destination)', navigation)
        self.assertIn('switchToSession(id, animated: true)', navigation)
        restore = navigation.split('func finishRunningShortcutIfNeeded', 1)[1]
        for guard in ['route != visit.session', 'navigationPath.isEmpty', 'pendingBackgroundNavigation == nil',
                      'selectedProjectID == visit.destination', 'deletingProjectIDs.contains(origin)']:
            self.assertLess(restore.index(guard), restore.index('selectProjectKeepingRoute(visit.origin)'))

    def test_creation_handshake_is_preserved(self):
        self.assertIn('queueFirstPrompt(prompt, projectID: project.id)', self.picker)
        self.assertIn('openCreatedChat = true', self.picker)
        disappear = self.picker.split('.onDisappear {', 1)[1]
        self.assertIn('openCreatedChat = false', disappear)
        self.assertIn('.newChatRequested', disappear)
        self.assertIn('onDismiss: {\n                routeGeneration = UUID()', self.nav)

    def test_shared_delete_and_single_manual_confirmation(self):
        self.assertIn('try await workspace.deleteProject(project)', self.picker)
        self.assertIn('try await workspace.deleteProject(project)', self.detail)
        self.assertEqual(self.views.count('confirmationDialog('), 1)
        self.assertIn('全部源文件', self.views)
        self.assertIn('关联聊天（含子会话和会话文件）', self.views)
        self.assertIn('role: .cancel', self.views)

    def test_real_identity_bound_request_before_local_destruction(self):
        request = self.delete.index('DevelopmentAPI.send(ProjectDeleteRequest(projectID: project.id, projectName: project.name))')
        identity = self.delete.index('response.projectID == project.id, response.projectName == project.name')
        for mutation in ['deletedProjectIDs.insert', 'projects.removeAll', 'tearDownForDeletion', 'deleteSession(id)', 'removeProjectLinks(', '.sessionsDeletedElsewhere']:
            self.assertLess(request, identity)
            self.assertLess(identity, self.delete.index(mutation))
        self.assertNotIn('catch', self.delete)  # errors propagate to the visible view state
        self.assertIn('catch { deletionProblem = error.localizedDescription }', self.picker)
        self.assertIn('catch { problem = error.localizedDescription }', self.detail)

    def test_guard_precedes_first_await_and_releases_on_failure(self):
        self.assertLess(self.delete.index('guard !deletingProjectIDs.contains'), self.delete.index('try await'))
        self.assertLess(self.delete.index('deletingProjectIDs.insert'), self.delete.index('try await'))
        self.assertIn('defer { deletingProjectIDs.remove(project.id) }', self.delete)
        self.assertIn('$0.id == project.id && $0.name == project.name', self.delete)
        self.assertIn('.disabled(workspace.deletingProjectIDs.contains(project.id))', self.picker)

    def test_children_notification_and_draft_cleanup(self):
        self.assertIn('sessionIdsWithDescendants(roots)', self.delete)
        self.assertIn('userInfo: ["ids": Array(ids)]', self.delete)
        cleanup = self.store.split('func removeProjectLinks(', 1)[1].split('func context(', 1)[0]
        for text in ['sessionProjects = sessionProjects.filter', 'draftProjects = draftProjects.filter', 'firstPrompts.removeValue', 'interactions.removeValue', 'if selectedProjectID == id { select(nil) }']:
            self.assertIn(text, cleanup)
        self.assertIn('loaded.filter { !deletedProjectIDs.contains($0.id) }', self.store)

    def test_native_close_refusal_still_blocks_source_removal(self):
        dispatch = (R / 'DevKit/Apelin/Apelind/Dispatch/ProjectHandler.swift').read_text()
        self.assertLess(dispatch.index('AgentHandler.closeSessions(ofProject:'), dispatch.index('host.forward(bound, to: .build)'))
        agent = (R / 'DevKit/Apelin/Apelind/Dispatch/AgentHandler.swift').read_text()
        self.assertIn('so the project was not deleted', agent)
        for text in ['kill(', 'killall', 'pkill', 'buildCancel']:
            self.assertNotIn(text, self.delete)

    def test_development_management_stays_accessible(self):
        home = (D / 'DevelopmentHomeView.swift').read_text()
        self.assertNotIn('Section("项目")', home)
        self.assertNotIn('DevelopmentProjectView(project: project)', home)
        self.assertIn('Button("所有项目…")', self.nav)
        self.assertIn('DevelopmentNewProjectView(onCreated:', self.nav)
        for view in ['DevelopmentFileTreeView', 'DevelopmentGitView', 'DevelopmentDistributionView', 'DevelopmentNativeTerminalView', 'DevelopmentDiagnosticsView']:
            self.assertIn(view + '(', self.detail)

    def test_fixed_menu_order_and_legacy_availability(self):
        menu = self.nav.split('projectButton(nil, title: "通用聊天"', 1)[1].split('.padding(.horizontal', 1)[0]
        self.assertLess(menu.index('ForEach(recent)'), menu.index('Menu("更多项目")'))
        self.assertLess(menu.index('Menu("更多项目")'), menu.index('Button("所有项目…")'))
        self.assertIn('.modifier(DevelopmentProjectMenuOrder())', menu)
        self.assertIn('if #available(iOS 16.0, *) { content.menuOrder(.fixed) }', self.nav)
        self.assertIn('workspace.select(id)', self.nav)

class RunningSidebarContracts(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cv = R / 'src/ios/Views/ContentView'
        cls.listing = (cv / 'ContentView+SessionList.swift').read_text()
        cls.state = (cv / 'Sidebar/SidebarGroups.swift').read_text().split('// BEGIN sidebar activity decisions', 1)[1]
        cls.view = (cv / 'ContentView.swift').read_text()
        cls.row = (cv / 'Sidebar/SessionRow.swift').read_text()
        cls.refresh = (cv / 'ContentView+SessionRefresh.swift').read_text()

    def test_only_membership_drives_list(self):
        for field in ['activeSessions', 'busySessions', 'delegatingSessions', 'draftAliases', 'suspendedSessions']:
            self.assertIn('$' + field, self.state)
        for field in ['sessionToolInfo', 'currentToolStatus', 'objectWillChange']:
            self.assertNotIn(field, self.state)
        self.assertIn('if next != snapshot { snapshot = next }', self.state)
        for view in [self.row, self.view, (D / 'DevelopmentNavigation.swift').read_text()]:
            self.assertNotIn('= SessionActivityTracker.shared', view)
        self.assertIn('lhs.isActive == rhs.isActive', self.row)
        self.assertIn('lhs.isSuspended == rhs.isSuspended', self.row)

    def test_running_is_not_timer_or_draft_badge(self):
        self.assertIn('loops.subtracting(waiting).union(parents)', self.state)
        self.assertIn('busy: tracker.resolvedBusySessionIds', self.state)
        self.assertIn('for id in live.running { retiring[id] = nil }', self.state)
        self.assertIn('self.retiring[id] == token', self.state)
        self.assertIn('self.update(expiring: id)', self.state)
        self.assertNotIn('Timer.', self.state)

    def test_both_layouts_and_empty_scope(self):
        self.assertEqual(self.listing.count('SidebarRunningCard(items: shortcuts'), 2)
        self.assertEqual(self.listing.count('visibleRows.isEmpty && shortcuts.isEmpty'), 2)
        self.assertEqual(self.listing.count('groupedSessionIDs(visibleRows)'), 2)
        card = self.listing.split('private var runningShortcuts:', 1)[1]
        for token in ['!showSearchBar, !isSelecting', 'sessionsByIdCache[id]', '!chat.isChild', '!chat.isRemote',
                      'deletingProjectIDs.contains(projectID)', 'expanded = false', 'locks.isVisuallyLocked(item.id)',
                      'if !locked', 'actions.send(.openRunning(id))']:
            self.assertIn(token, card)
        for token in ['.tag(', 'filteredSessions', 'listSessions()', 'sessionForRow(']:
            self.assertNotIn(token, card)
        self.assertNotIn('a.current != b.current', self.state)
        self.assertIn('let ids = sidebarActivityTracker.runningOrder', card)
        self.assertNotIn('result.sorted', card)
        self.assertIn('retained + live.subtracting(retained).sorted()', self.state)
        self.assertIn('stableOrder(previous: runningOrder, live: displayed)', self.state)
        self.assertNotIn('updatedAt', self.state)

    def test_notice_routes_and_launch(self):
        agent = R / 'src/ios/Agent'
        center = (agent / 'Background/BackgroundKeepAliveManager.swift').read_text()
        intent = (agent / 'Intents/SendPromptIntent.swift').read_text()
        nav = (R / 'src/ios/Views/ContentView/ContentView+Navigation.swift').read_text()
        self.assertIn('openNotice(sessionID: sid, eventID: event.id)', center)
        self.assertIn('openNotice(sessionID: sessionId, eventID: eventID, childID: childID)', intent)
        self.assertNotIn('navigatingSessionID', center + intent + self.view)
        notice = center.split('func openNotice(', 1)[1].split('private func pruneStale', 1)[0]
        self.assertNotIn('.select(', notice)
        self.assertLess(notice.index('setPending(sid)'), notice.index('.openSessionFromIntent'))
        self.assertIn('guard ticket == latestTap', notice)
        self.assertIn('openNoticeTarget(notificationTarget)', self.view)
        self.assertIn('openNoticeTarget(sessionId)', self.view)
        route = nav.split('func openNoticeTarget(', 1)[1].split('private func selectProjectKeepingRoute', 1)[0]
        self.assertLess(route.index('selectProjectKeepingRoute('), route.index('switchToSession(id)'))

    def test_signals_and_group_slots(self):
        compact = (R / 'src/ios/Agent/Chat/AIChatViewModel+Compaction.swift').read_text()
        grouping = (R / 'src/ios/Views/ContentView/ContentView+SidebarGrouping.swift').read_text()
        self.assertIn('defer { SidebarCompactions.shared.end(sessionId) }', compact)
        self.assertEqual(compact.count('SidebarCompactions.shared.begin(sessionId)'), 1)
        self.assertIn('SidebarSessionSignals(sessionID: item.id)', self.listing)
        self.assertEqual(self.row.count('SidebarSessionSignals(sessionID: session.id)'), 2)
        self.assertIn('Signal($0[sessionID]) }.removeDuplicates()', self.row)
        self.assertIn('stableRows(ids, order: key.runningOrder)', grouping)
        self.assertIn('zip(slots, order.filter', self.state)

    def test_covered_preview_and_idle_workspace(self):
        self.assertIn('activeToolSheet != nil || showTerminal', self.refresh)
        self.assertIn('coveredPreviewPending, activeToolSheet == nil, !showTerminal', self.refresh)
        self.assertEqual(self.view.count('resumeCoveredPreviewIfNeeded()'), 2)
        self.assertIn('if folders != visible', self.refresh)
        self.assertIn('await workspace.reload(silently: true)', (D / 'DevelopmentNavigation.swift').read_text())
        self.assertIn('if projects != visible', (D / 'DevelopmentWorkspaceStore.swift').read_text())
        render = (R / 'src/ios/Agent/Chat/AIChatViewModel+StreamingUI.swift').read_text().split('func cacheAttributedString(', 1)[1]
        guard = render.split('if isProcessing, block.cachedMarkdown != nil', 1)[1].split('let content = block.cachedMarkdown', 1)[0]
        for token in ['!ViewModelCache.shared.isOnScreen(sid)', 'block.cachedAttributedString = nil', 'return']:
            self.assertIn(token, guard)
        self.assertNotIn('block.content =', guard)

if __name__ == '__main__':
    unittest.main(verbosity=2)
