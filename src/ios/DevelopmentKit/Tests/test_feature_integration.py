#!/usr/bin/env python3
"""Source/schema regressions; NOT Swift type checking, device tests or UI execution."""
from pathlib import Path
import re,unittest,json
R=Path(__file__).resolve().parents[4]
D=R/'src/ios/DevelopmentKit'
P=R/'DevKit/Apelin/Packages/ApelinKit/Sources'
def read(p): return p.read_text()
class Integration(unittest.TestCase):
 def test_schema_serializes_null_examples(self):
  self.assertIn('JSONCoding.encode($0.example), options: [.fragmentsAllowed]',read(D/'DevelopmentOperations.swift'))
 def test_transfer_descriptor_chain(self):
  for f in ['DevelopmentAPI.swift','MinisDevBridge.swift','MinisDevOffload.m']:
   self.assertIn('transferInspect',read(D/f))
  s=read(D/'DevelopmentRuntime.swift')
  self.assertIn('case .transferInspect:',s);self.assertIn('slot == 0',s)
 def test_identity_no_original_runtime_guard(self):
  s=read(D/'DevelopmentRuntime.swift')
  self.assertIn('/Applications/ZengniuMinis.app/ZengniuMinis',s)
  self.assertNotIn('dev.openminis.devkit',s)
 def test_template_identity_not_application_identity(self):
  s=read(D/'DevelopmentNewProjectView.swift')
  self.assertIn('"dev.openminis.devkit.workspace/empty"',s)
  self.assertNotIn('DataFolder.bundleIdentifier + ".workspace',s)
  self.assertIn('seen.insert($0.id).inserted',s)
 def test_project_counter_is_unread_idle(self):
  s=read(D/'DevelopmentWorkspaceStore.swift');self.assertIn('unread.subtracting(working)',s)
  self.assertIn('draftProjects[draftID] = selectedProjectID ?? ""',s)
 def test_chat_wires_existing_menu_and_prompt(self):
  self.assertIn('DevelopmentChatActionsModifier(vm: vm, sessionID: sessionId, draftID: draftId)',read(R/'src/ios/Views/Chat/AIChatView/AIChatView.swift'))
  self.assertIn('DevelopmentWorkspaceStore.shared.context(for: sessionId ?? draftId)',read(R/'src/ios/Agent/Chat/AIChatViewModel+SystemPrompt.swift'))
  self.assertIn('adoptDraft(draftId, sessionID: session.id)',read(R/'src/ios/Agent/Chat/AIChatViewModel+Persistence.swift'))
 def test_fila_scheme(self):
  s=read(D/'DevelopmentProjectsView.swift');self.assertIn('components.scheme = "fila"',s)
  self.assertIn('URLQueryItem(name: "tab", value: "new")',s);self.assertNotIn('scheme = "filza"',s)
 def test_task_stream_key_and_atomic_terminal(self):
  s=read(D/'DevelopmentTaskView.swift');self.assertIn('handle.kind == .logStream ? "stream" : "taskID"',s)
  self.assertLess(s.index('var expected = cursor'),s.index('lines.append(text)'))
  self.assertIn('batch.state.isTerminal',s)
 def test_git_task_scope_and_sequence(self):
  s=read(D/'DevelopmentGitTaskView.swift');self.assertIn('batch.taskID == handle.taskID',s)
  self.assertIn('event.seq == expected.next',s);self.assertIn('batch.state.isTerminal',s)
 def test_terminal_eof_cancel(self):
  s=read(D/'DevelopmentTerminalChannel.swift');self.assertIn('count == 0 { self.reader.cancel()',s)
  self.assertIn('bytesWritten',s)
 def test_file_write_conditional(self):
  s=read(D/'DevelopmentRuntime.swift');self.assertIn('current["sha256"] as? String == expected',s)
  self.assertIn('fields["createOnly"]?.boolValue == true',s)
 def test_external_manifest_script_bind_and_worker_recheck(self):
  s=read(P/'ApelinBuild/Pipeline/ExternalBuildApproval.swift')
  for term in ['members["manifest"] = manifest','members["scriptSHA256"]','declaration.interpreter.rawValue','declaration.arguments'] : self.assertIn(term,s)
  w=read(P/'ApelinBuild/Worker/BuildWorker.swift');self.assertIn('descriptionDigests: digests',w)
  self.assertLess(w.index('ExternalBuildApproval.verify(request.approvedBuildDigest'),w.index('return try ExternalBuild.run'))
 def test_global_project_instructions_not_ui_only(self):
  s=read(D/'DevelopmentWorkspaceStore.swift');self.assertIn('instructionStore.read(.allChats)',s);self.assertIn('instructionStore.read(.project(project.id))',s)
  self.assertIn('replacing: previous',read(D/'DevelopmentNativeSettingsInstructions.swift'))
 def test_parked_drafts_are_project_scoped(self):
  s=read(R/'src/ios/Agent/Chat/ChatLifecycleSupport.swift')
  self.assertIn('draftParkingKey(groupID: groupId, draftID: vm.draftId)',s)
  self.assertIn('draftParkingKey(groupID: groupId), now: parkedDraftClock()',s)
 def test_scheduled_and_helper_inherit_project(self):
  for name in ['HelperRunner.swift','ScheduledJobRunner.swift']:
   s=read(R/'src/ios/Agent/Jobs'/name)
   self.assertIn('DevelopmentWorkspaceStore.shared.projectID(for: parentSid)',s)
 def test_first_prompt_not_consumed_when_composer_occupied(self):
  self.assertIn('if vm.inputText.isEmpty, let prompt = workspace.takeFirstPrompt',read(D/'DevelopmentNavigation.swift'))
 def test_screen_actions_keep_host_refusal_and_confirmation(self):
  c=read(D/'DevelopmentOperations+Coverage.swift');self.assertIn('.uiAction: "targetID action"',c);self.assertNotIn('refusedBundleIDs',c)
  r=read(D/'DevelopmentRuntime.swift');self.assertIn('protected["refusedBundleIDs"]',r)
  self.assertIn('case .captureScreen, .readUITree, .uiAction,',read(D/'DevelopmentOperations.swift'))
  self.assertIn('capture.image.index == 0',r)
 def test_new_ui_not_manual_console(self):
  s=read(D/'DevelopmentHomeView.swift');settings=read(R/'src/ios/Views/Settings/SettingsSheet.swift')
  self.assertNotIn('TextEditor',s)
  for view in ['DevelopmentEnvironmentView()','DevelopmentGitSettingsView()','DevelopmentNativeSettingsView()']:
   self.assertIn(view,settings);self.assertNotIn(view,s)
if __name__=='__main__': unittest.main(verbosity=2)
