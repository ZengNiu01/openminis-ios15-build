#!/usr/bin/env python3
"""Native rename source contracts; not Apple/UI execution."""
from pathlib import Path
import unittest
R=Path(__file__).resolve().parents[1]
N=(R/'src/ios/DevelopmentKit/DevelopmentNavigation.swift').read_text()
T=(R/'src/ios/Views/Chat/AIChatView/Toolbar/ChatToolbarHost.swift').read_text()
class Rename(unittest.TestCase):
 def test_menu_replaces_old_entry_in_place(self):
  self.assertNotIn('项目设置 / 重命名',T)
  self.assertIn('UIAction(title: "项目重命名"',T)
  self.assertIn('coordinator.parent.onDevelopmentAction("rename")',T)
 def test_no_old_detail_route_in_chat_modifier(self):
  self.assertNotIn('DevelopmentProjectView(project: project)',N)
  self.assertIn('case "rename", "project": DevelopmentProjectRenameSheet',N)
  self.assertIn('route == "rename" || route == "project"',N)
 def test_native_save_bound_to_current_project_not_name_lookup(self):
  body=N.split('private struct DevelopmentProjectRenameSheet',1)[1]
  self.assertIn('workspace.projectID(for: sessionID) == project.id',body)
  self.assertIn('DevelopmentAPI.send(ProjectRenameRequest(projectID: project.id, displayName: title))',body)
  for forbidden in ['ProjectCreateRequest','workspace.bind(','workspace.select(','BuildStartRequest']:
   self.assertNotIn(forbidden,body)
 def test_cancel_busy_and_refresh_failure_visible(self):
  body=N.split('private struct DevelopmentProjectRenameSheet',1)[1]
  for t in ['guard !busy','defer { busy = false }','Button("取消")','interactiveDismissDisabled(busy)','await workspace.reload()','if let error = workspace.error','Text(problem).foregroundColor(.red)','route' ]:
   if t!='route':self.assertIn(t,body)
  self.assertIn('if route != "rename" && route != "project"',N)
if __name__=='__main__':unittest.main(verbosity=2)
