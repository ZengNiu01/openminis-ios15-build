"""Navigation source contracts and path/state model; no SwiftUI/device run."""
from pathlib import Path
import unittest
R=Path(__file__).resolve().parents[4]
D=R/'src/ios/DevelopmentKit'
class Navigation(unittest.TestCase):
 def text(self,name):return (D/name).read_text()
 def test_modern_has_native_typed_registration(self):
  s=self.text('MinisLegacyNavigation.swift')
  self.assertIn('content.navigationDestination(for: type, destination: destination)',s)
  self.assertNotIn('.navigationDestination(for: AnyHashable.self)',s)
  self.assertIn('if let typed = value.base as? any Hashable { native.append(typed) }',s)
 def test_static_modern_stacks_have_no_custom_path_or_router(self):
  s=self.text('MinisLegacyNavigation.swift')
  static=s.split('// Static links and nested sheets',1)[1].split('} else {',1)[0]
  self.assertIn('SwiftUI.NavigationStack {',static)
  self.assertIn('.environment(\.minisNavigationRouter, nil)',static)
  self.assertIn('.environment(\.minisModernPath, nil)',static)
  self.assertNotIn('MinisNavigationPush',static)
 def test_legacy_recursion_only_legacy_host(self):
  s=self.text('MinisLegacyNavigation.swift')
  modern=s.split('@available(iOS 16.0, *)',1)[1].split('/// Only iOS15',1)[0]
  self.assertNotIn('router.destination',modern);self.assertNotIn('MinisNavigationPush',modern)
  self.assertIn('MinisLegacyNavigationHost(path: externalPath ?? $localPath',s)
  self.assertIn('router.path.wrappedValue.removeLast(router.path.wrappedValue.count - depth)',s)
 def test_modern_pop_preserves_path_prefix(self):
  values=['chat-a','chat-b','chat-c'];new_count=1
  if new_count<len(values):del values[new_count:]
  self.assertEqual(values,['chat-a'])
  self.assertIn('path.removeLast(path.count - updated.count)',self.text('MinisLegacyNavigation.swift'))
 def test_value_links_use_modern_bound_path(self):
  s=self.text('MinisLegacyNavigation.swift')
  self.assertIn('@Environment(\.minisModernPath) private var modernPath',s)
  self.assertIn('Button { modernPath.wrappedValue.append(value) }',s)
  self.assertIn('NavigationLink(value: value) { label }',s)
 def test_legacy_path_stores_no_new_system_type(self):
  s=self.text('MinisLegacyNavigation.swift').split('private final class')[0]
  self.assertIn('values: [AnyHashable]',s);self.assertNotIn(': SwiftUI.NavigationPath',s)
 def test_all_project_destinations_keep_real_views(self):
  s=self.text('DevelopmentProjectsView.swift')
  for view in ['DevelopmentFileTreeView','DevelopmentFileEditorView','DevelopmentNativeSettingsInstructionsView','DevelopmentGitView','DevelopmentDistributionView','DevelopmentNativeTerminalView','DevelopmentEnvironmentView','DevelopmentDiagnosticsView','DevelopmentProjectTransferView','DevelopmentTaskView']:
   self.assertIn(view+'(',s)
 def test_no_new_main_thread_wait(self):
  for name in ['MinisLegacyNavigation.swift','DevelopmentProjectsView.swift','DevelopmentNewProjectView.swift','DevelopmentGitView.swift','DevelopmentDistributionView.swift']:
   s=self.text(name)
   for forbidden in ['DispatchSemaphore(','.sync {','DispatchQueue.main.sync','waitUntilExit(']:self.assertNotIn(forbidden,s)
 def test_native_session_routes_still_use_session_identity(self):
  s=(R/'src/ios/Views/ContentView/ContentView+Layout.swift').read_text()
  # The compact layout has sibling navigation hosts. Identity comes from
  # the top String in the live path, not a push into the list's host.
  self.assertIn('var compactChatRouteID: String? { navigationPath.values.last?.base as? String }',s)
  stack=s.split('var stackLayout: some View',1)[1].split('private func compactChatContent',1)[0]
  self.assertIn('routeID: compactChatRouteID',stack)
  self.assertIn('currentRoute: { isWideLayout ? nil : compactChatRouteID }',stack)
  self.assertIn('compactChatContent(id: id, docked: docked)',stack)
  self.assertIn('.id(id)',stack)
  self.assertIn('previousStackSessionId = id',stack)
  chat=s.split('private func compactChatContent',1)[1].split('private func suspendCompactExitUI',1)[0]
  self.assertIn('AIChatView(sessionId: String(parts[2]), remoteDeviceId: String(parts[1])',chat)
  self.assertIn('AIChatView(sessionId: Self.isNewSessionId(id) ? nil : id',chat)
  self.assertIn('draftId: Self.isNewSessionId(id) ? id : nil',chat)
  self.assertEqual(chat.count('.id(id)'),2)
  back=s.split('private func returnFromCompactChat',1)[1].split('private var detailView',1)[0]
  self.assertLess(back.index('guard compactChatRouteID == expectedRoute else { return }'),back.index('navigationPath.removeLast()'))
  self.assertIn('currentStackSessionId = compactChatRouteID',back)
if __name__=='__main__':unittest.main(verbosity=2)
