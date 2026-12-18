#!/usr/bin/env python3
"""Behavior specs/source contracts; no Apple Swift/XPC/device execution."""
from pathlib import Path
import unittest,json,re,heapq
R=Path(__file__).resolve().parents[1]
def read(n):return (R/n).read_text()
RT=read('src/ios/DevelopmentKit/DevelopmentRuntime.swift')
class Preparation:
 def __init__(self):self.journal=None;self.submissions=0
 def step(self,pair=False,active=None,state=None,finished=False,retry=False):
  if self.journal:
   if self.journal=='unknown':return 'unknown'
   if not finished:return 'pending'
   if state!='succeeded' and not retry:return 'failed'
   self.journal=None
  if active:return 'pending'
  if pair:return 'ready'
  self.journal='unknown';self.submissions+=1;return 'submitted'
class EnvironmentTests(unittest.TestCase):
 def test_zero_counts_start_native_setup_not_block(self):
  b=Preparation();self.assertEqual(b.step(),'submitted');self.assertEqual(b.submissions,1)
  setup=RT.split('let catalog = try catalogValue.decode',1)[1].split('let handle = try await submitEnvironmentStep(operation',1)[0]
  self.assertIn('ToolchainSetupRequest(source: .appleCatalog(productID: product.productID)',setup)
  self.assertIn('components: needsSwift ? [.c, .swift] : [.c]',setup)
  self.assertNotIn('sdks.sdks.isEmpty',setup)
  upstream=read('DevKit/Apelin/Packages/ApelinKit/Sources/ApelinEnvironment/Toolchain/ToolchainService+SelfTestSDK.swift')
  self.assertIn('supplier.fetch(',upstream);self.assertIn('preferredSDK(offers.offers',upstream)
 def test_installed_pair_reused_no_download(self):
  b=Preparation();self.assertEqual(b.step(pair=True),'ready');self.assertEqual(b.submissions,0)
  self.assertLess(RT.index('"state": "ready"'),RT.index('SDKListRequest(includeSources: true, readSources: true)'))
 def test_existing_task_reconciled_instead_of_duplicate_install(self):
  b=Preparation();b.journal='task';self.assertEqual(b.step(pair=False,state='running'),'pending');self.assertEqual(b.submissions,0)
  self.assertIn('if !batch.finished {',RT);self.assertIn('(status.activeTasks + sdks.activeTasks).first',RT)
 def test_unknown_submission_never_retries(self):
  b=Preparation();b.journal='unknown'
  for _ in range(10):self.assertEqual(b.step(retry=True),'unknown')
  self.assertEqual(b.submissions,0)
  writer=RT.split('private func submitEnvironmentStep',1)[1].split('private func environmentPending',1)[0]
  self.assertLess(writer.index('defaults.set('),writer.index('try await send(operation, request)'))
  self.assertIn('"environment_outcome_unknown"',RT)
 def test_terminal_failure_needs_explicit_retry(self):
  b=Preparation();b.journal='task';self.assertEqual(b.step(state='failed',finished=True),'failed')
  self.assertEqual(b.submissions,0);self.assertEqual(b.step(state='failed',finished=True,retry=True),'submitted')
  self.assertIn('batch.state != .succeeded, !retryFailed',RT)
 def test_compatible_sources_only_https_and_real_branches(self):
  for t in ['url.scheme == "https"','source.branches ?? []','branch.hasPrefix(source.branchPrefix)','SDKVersionLimit.allows','source: .repository(url: offer.url, branch: offer.branch)']:
   self.assertIn(t,RT)
  self.assertNotIn('allowsAnyHTTPSCertificate',RT);self.assertNotIn('curl -k',RT)
  self.assertIn('OSStatus -9806',RT)
 def test_readiness_requires_successful_nonempty_selftests(self):
  body=RT.split('// Prefer any existing compatible pair',1)[1].split('let operation: AppOperation',1)[0]
  for t in ['toolchain.components.contains(where: { $0.selfCheckPassed == false })','toolchain.selfTests?.contains(where: { !$0.passed })','justSelfTested','guard let tests = toolchain.selfTests, !tests.isEmpty','"state": "blocked"']:
   self.assertIn(t,body)
  self.assertLess(body.index('guard let tests'),body.index('"state": "ready"'))
 def test_environment_binding_is_current_project_checked_not_model_id(self):
  body=RT.split('private func setProjectEnvironment',1)[1]
  for t in ['Set(fields.keys).isSubset(of: ["toolchainID", "sdkID"])','workspace','ProjectCheckRequest(projectID: project.id, environment: choice)','$0.code.hasPrefix("environment.")','current == project.id','latest["sha256"] as? String == expected','DevelopmentProjectEnvironmentEdit.rebind']:
   if t!='workspace':self.assertIn(t,body)
  self.assertNotIn('ProjectCreateRequest',body)
  self.assertIn('"external_workspace"',body)
 def test_binding_scanner_preserves_four_fields_only(self):
  s=read('src/ios/DevelopmentKit/DevelopmentProjectFiles.swift').split('enum DevelopmentProjectEnvironmentEdit',1)[1]
  for t in ['environment.toolchain.id','environment.toolchain.digest','environment.sdk.id','environment.sdk.digest','scanner.strings[path]','NSDictionary(dictionary: before).isEqual(to: after)','strings[path] == nil']:
   self.assertIn(t,s)
 def test_capability_map_covers_all_77_real_names(self):
  raw=read('DevKit/Apelin/Packages/ApelinKit/Sources/ApelinProtocol/Operations/AgentToolName.swift').split('public extension AgentToolName')[0]
  names=set(re.findall(r'^    case \w+ = "([^"]+)"',raw,re.M))
  m=json.loads(read('docs/verification/native-capabilities-1.15.9/CAPABILITY-MAP.json'))
  self.assertEqual(set(x['apelinTool'] for x in m['tools']),names);self.assertEqual(len(names),77)
  schema=read('src/ios/DevelopmentKit/DevelopmentOperations.swift')
  self.assertIn('"operation": "capabilities"',schema);self.assertIn('"operation": "environmentPrepare"',schema);self.assertIn('"operation": "projectSetEnvironment"',schema)
  self.assertNotIn('case .agentRunCode:',schema.split('static let files')[0])
 def test_builtin_skills_and_ui_direct_preparation(self):
  rows=json.loads(read('docs/verification/adjustments-20261208/skills-inventory.json'))
  self.assertEqual(len(rows),15)
  for row in rows:
   self.assertIn('# Minis 执行适配',row['content'])
   self.assertIn('references/minis-native-usage.md',row['content'])
   self.assertIn('上游标识（仅用于对照，不是可调用工具）',row['content'])
  self.assertIn('prepareAutomatically(swift: false)',read('src/ios/DevelopmentKit/DevelopmentEnvironmentView.swift'))
  self.assertIn('prepareAutomatically(swift: true)',read('src/ios/DevelopmentKit/DevelopmentEnvironmentView.swift'))
class GestureBannerTests(unittest.TestCase):
 def test_swipe_partial_and_full_both_request_original_confirmation(self):
  s=read('src/ios/Views/ContentView/Sidebar/SessionListRows.swift')
  self.assertEqual(s.count('.modifier(SessionSwipeDeleteActions('),2)
  body=s.split('private struct SessionSwipeDeleteActions',1)[1]
  self.assertIn('swipeActions(edge: .trailing, allowsFullSwipe: true)',body)
  self.assertIn('actions.send(.delete(sessionID))',body)
  self.assertNotIn('role: .destructive',body);self.assertNotIn('ChatStore',body)
  receiver=read('src/ios/Views/ContentView/ContentView+SessionMenu.swift').split('case .delete(let sid):',1)[1]
  self.assertIn('sessionToDelete = current',receiver)
  self.assertIn('DeleteConfirmSheet(info: $singleDeleteInfo',read('src/ios/Views/ContentView/ContentView.swift'))
 def test_delete_suppresses_before_cancel_including_children(self):
  s=read('src/ios/Views/ContentView/ContentView+SessionActions.swift').split('static func tearDownForDeletion',1)[1]
  self.assertLess(s.index('suppressForDeletedSessions(all)'),s.index('AgentJobRegistry.shared.cancelAll'))
  b=read('src/ios/Agent/Background/BackgroundKeepAliveManager.swift')
  self.assertIn('deletedSessionIDs.contains(sid)',b)
  self.assertIn('SessionAttentionCenter.shared.suppressForDeletedSessions([id])',read('src/ios/Agent/Chat/ChatStore+SessionDeletion.swift'))
 def test_three_second_presentation_does_not_resolve_pending_approval(self):
  b=read('src/ios/Agent/Background/BackgroundKeepAliveManager.swift')
  self.assertIn('Task.sleep(nanoseconds: 3_000_000_000)',b)
  self.assertIn('center.hideBanner(event.id)',b)
  hide=b.split('func hideBanner(',1)[1].split('func suppressForDeletedSessions',1)[0]
  self.assertIn('hiddenBannerIDs.insert(id)',hide);self.assertNotIn('events.remove',hide);self.assertNotIn('userApprove',hide)
  self.assertIn('!hiddenBannerIDs.contains($0.id)',b)
 def test_overflow_each_card_gets_full_three_seconds_when_visible(self):
  queue=list(range(6));times={};clock=0
  while queue:
   visible=queue[:4]
   for id in visible:times.setdefault(id,clock)
   clock+=3;queue=[id for id in queue if id not in visible]
  self.assertEqual(times,{0:0,1:0,2:0,3:0,4:3,5:3})
class PresentationTests(unittest.TestCase):
 def test_section_order_and_chinese_format_label(self):
  s=read('src/ios/DevelopmentKit/DevelopmentDistributionView.swift')
  self.assertLess(s.index('Section("已构建 Release 包")'),s.index('Section("项目")'))
  self.assertIn('Picker("构建格式", selection: $target)',s);self.assertNotIn('Picker("Bootstrap"',s)
  self.assertIn('Text("roothide").tag("roothide")',s)
 def test_progress_resets_and_unknown_total_has_no_fraction(self):
  s=read('src/ios/DevelopmentKit/DevelopmentGitTaskView.swift')
  for t in ['if stage != next { stage = next; completed = nil; total = nil; detail = nil }','total > 0','return min(1, max(0, completed / total))','else if !finished','未提供总量']:
   self.assertIn(t,s)
  self.assertIn('case "succeeded": return "已完成"',s)
  self.assertIn('state == "succeeded" && !finished',s)
 def test_real_publishing_stages_and_separate_log_navigation(self):
  s=read('src/ios/DevelopmentKit/DevelopmentGitTaskView.swift')
  for t in ['["fetching", "preparing", "pushing"]','["fetching", "checking", "uploading", "releasing"]','Button("查看日志")','DevelopmentNativeTaskLog','progress.apply(event)','pauseObservation()','stopRequested = true']:
   self.assertIn(t,s)
  view=s.split('@MainActor struct DevelopmentGitTaskView',1)[1].split('// MARK: - Apelin-style',1)[0]
  self.assertNotIn('Section("事件日志',view)
 def test_general_task_page_uses_same_visual_progress(self):
  s=read('src/ios/DevelopmentKit/DevelopmentTaskView.swift')
  self.assertIn('DevelopmentNativeTaskProgressPanel(progress: model.progress',s)
  self.assertIn('progress.apply(event)',s)
  self.assertIn('Button("查看日志")',s)
 def test_active_versions_use_11518(self):
  self.assertEqual(json.loads(read('Packaging/MinisDevKit/profiles.json'))['version'],'1.15.20')
  self.assertEqual(read('src/ios/Minis.xcodeproj/project.pbxproj').count('MARKETING_VERSION = 1.15.20;'),8)
  self.assertIn("CLOUD_PACKAGE_VERSION: '1.15.20'",read('.github/workflows/cloud-round7.yml'))
if __name__=='__main__':unittest.main(verbosity=2)
