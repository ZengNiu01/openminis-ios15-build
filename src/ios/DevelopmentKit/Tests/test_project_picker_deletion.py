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
        for text in ['activeToolSheet = nil', 'pendingBackgroundNavigation = nil', 'pendingNewChatAfterPop = false', 'selectedSessionId = nil', 'currentStackSessionId = nil', 'navigationPath = MinisNavigationPath()']:
            self.assertIn(text, handler)
        self.assertNotIn('handleNewChatRequest()', handler)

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

if __name__ == '__main__':
    unittest.main(verbosity=2)
