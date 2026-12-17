#!/usr/bin/env python3
"""Virtual behavior, real SQLite fixtures and production-source contracts.
No Apple Swift typecheck, UIKit layout or OS notification execution is implied.
"""
from pathlib import Path
import importlib.util,json,re,sqlite3,tempfile,unittest
R=Path(__file__).resolve().parents[1]
def text(n):return (R/n).read_text()
B=text('src/ios/Agent/Background/BackgroundKeepAliveManager.swift')
N=text('src/ios/Views/ContentView/ContentView+Navigation.swift')
class Queue:
 def __init__(self):self.rows=[];self.dismissed=set();self.sent=set();self.deliveries=[];self.active='p2-s3'
 def publish(self,id,sid,kind='paused',away=False,enabled=True,authorized=True):
  if id in self.dismissed:return
  if sid==self.active and not away and kind in ['outcome','compactComplete']:
   self.dismissed.add(id);return
  if id not in [x[0] for x in self.rows]:self.rows.insert(0,(id,sid,kind))
  if away and enabled and authorized and id not in self.sent:self.sent.add(id);self.deliveries.append(id)
 def visible(self):return [x for x in self.rows if x[1]!=self.active][:4]
 def dismiss(self,id):self.dismissed.add(id);self.rows=[x for x in self.rows if x[0]!=id]
 def resolve(self,id):self.dismiss(id)
class AttentionTests(unittest.TestCase):
 def test_four_visible_newest_first_overflow_promotes(self):
  q=Queue()
  for i in range(7):q.publish(str(i),'other-'+str(i))
  self.assertEqual([r[0] for r in q.visible()],['6','5','4','3']);self.assertEqual(len(q.rows),7)
  q.dismiss('6');self.assertEqual([r[0] for r in q.visible()],['5','4','3','2'])
  self.assertIn('.prefix(4)',B);self.assertIn('events.insert(Event(',B);self.assertIn('at: 0)',B)
 def test_same_project_and_cross_project_both_notify(self):
  q=Queue();q.active='p1-s2';q.publish('a','p1-s1');q.publish('b','p2-s3');q.publish('self','p1-s2')
  self.assertEqual([r[0] for r in q.visible()],['b','a'])
  self.assertIn('$0.sessionID != visibleSessionID',B)
 def test_background_system_only_once_and_permission_respected(self):
  q=Queue()
  q.publish('a','p1-s1',away=True,authorized=False);self.assertEqual(q.deliveries,[])
  q.publish('a','p1-s1',away=True,enabled=False);self.assertEqual(q.deliveries,[])
  q.publish('a','p1-s1',away=True);q.publish('a','p1-s1',away=True)
  self.assertEqual(q.deliveries,['a'])
  self.assertIn('getNotificationSettings',B);self.assertIn('keepAlive.backgroundNotificationsEnabled',B)
  self.assertNotIn('requestAuthorization',B.split('final class SessionAttentionCenter',1)[1])
 def test_read_or_dismissed_event_does_not_reappear(self):
  q=Queue();q.active='a';q.publish('done','a','outcome');q.publish('done','a','outcome',away=True)
  self.assertEqual(q.rows,[]);self.assertEqual(q.deliveries,[])
  q.publish('problem','b');q.dismiss('problem');q.publish('problem','b',away=True);self.assertEqual(q.rows,[])
  self.assertIn('taskAttention.dismissed.v1',B);self.assertIn('guard !dismissedIDs.contains(id)',B)
 def test_resolution_exact_id_not_other_session(self):
  q=Queue();q.publish('a','s1');q.publish('b','s2');q.resolve('a');self.assertEqual([r[0] for r in q.rows],['b'])
  self.assertIn('func resolveKey(sessionID: String?, key: String)',B)
  self.assertIn('kind: "approval"',text('src/ios/DevelopmentKit/DevelopmentApprovalGate.swift'))
 def test_click_uses_live_project_and_real_session(self):
  branch=B.split('func open(_ event:',1)[1].split('private func save()',1)[0]
  self.assertIn('ChatStore.shared.getSession(sid)',branch)
  self.assertIn('projectID(for: sid)',branch);self.assertIn('NotificationNavigationStore.shared.setPending(sid)',branch)
  self.assertIn('.openSessionFromIntent',branch)
  self.assertNotIn('createSession(',branch)
 def test_overlay_above_sheets_preserves_focus_and_empty_touch_passthrough(self):
  self.assertIn('window.windowLevel = .alert + 1',B)
  self.assertNotIn('makeKeyAndVisible()',B)
  self.assertIn('bannerFrames.values.contains',B)
  self.assertIn('SessionAttentionWindowInstaller()',text('src/ios/MinisApp.swift'))
  self.assertIn('value.translation.height < -35',B)
  self.assertIn('!lock.appIsLocked',B)
 def test_compaction_pause_outcome_and_confirm_all_wired(self):
  self.assertIn('kind: "compacting"',text('src/ios/Agent/Chat/AIChatViewModel+Compaction.swift'))
  self.assertIn('kind: success ? "compactComplete" : "compactFailed"',text('src/ios/Agent/Chat/AIChatViewModel+Compaction.swift'))
  self.assertIn('kind: "paused"',text('src/ios/Agent/Chat/AIChatViewModel+AgentLoop.swift'))
  self.assertIn('kind: "paused"',text('src/ios/Agent/Chat/AIChatViewModel+TurnCompletion.swift'))
  self.assertIn('kind: "permission"',text('src/ios/Agent/Offload/OffloadPermissionManager.swift'))
  self.assertIn('kind: "question"',text('src/ios/Agent/Chat/UserAskCenter.swift'))
  self.assertIn('kind: "configApproval"',text('src/ios/Shared/Config/Confirm/ConfigConfirmationGate.swift'))
 def test_completion_no_longer_requires_background_task_handle(self):
  s=text('src/ios/Agent/Chat/AIChatViewModel+BackgroundTask.swift')
  self.assertLess(s.index('publishTaskAttention(backgroundTimeExpired:'),s.index('guard backgroundTaskID != .invalid else { return }'))
  self.assertIn('BackgroundTurnOutcome.decide(',B)
  self.assertIn('case .interrupted: title = "会话已暂停"',B)
 def test_privacy_masks_system_and_banner_content(self):
  self.assertIn('privacy ? "Minis 任务状态更新"',B)
  self.assertIn('liveActivityPrivacyMode ? "请打开对应会话查看任务状态。"',B)
  self.assertIn('content.body = "有一项会话请求等待你回答或确认',text('src/ios/Agent/Chat/UserAskCenter.swift'))
class PageAndVersionTests(unittest.TestCase):
 def test_active_versions_match_deb_app_extensions(self):
  version='1.15.18'
  self.assertEqual(json.loads(text('Packaging/MinisDevKit/profiles.json'))['version'],version)
  pbx=text('src/ios/Minis.xcodeproj/project.pbxproj')
  self.assertEqual(pbx.count(f'MARKETING_VERSION = {version};'),8)
  self.assertNotIn('MARKETING_VERSION = 1.15.16;',pbx)
  build=text('scripts/cloud-build.sh')
  self.assertIn(f'MARKETING_VERSION="${{CLOUD_PACKAGE_VERSION:-{version}}}"',build)
  self.assertIn(f'--version "${{CLOUD_PACKAGE_VERSION:-{version}}}"',build)
  codemagic=text('codemagic.yaml')
  self.assertIn(f'CLOUD_PACKAGE_VERSION: "{version}"',codemagic)
  self.assertIn('name: Minis 1.15.18 DEB',codemagic)
  self.assertIn(f"os.environ.get('CLOUD_PACKAGE_VERSION', '{version}')",text('scripts/cloud-prepare.py'))
  prep=text('scripts/cloud-prepare.py')
  self.assertIn("settings['INFOPLIST_KEY_CFBundleShortVersionString'] = release_version",prep)
  self.assertIn("('Minis', 'MinisShare', 'MinisFileProvider', 'AgentWidgetExtension')",prep)
  self.assertIn(f"default='{version}'",text('tools/minis-stage.py'))
  self.assertIn(f"default: '{version}'",text('.github/workflows/cloud-build.yml'))
  self.assertIn(f"CLOUD_PACKAGE_VERSION: '{version}'",text('.github/workflows/cloud-round7.yml'))
 def test_packagers_bind_deb_version_to_app_and_extensions(self):
  package=text('scripts/cloud-package.py')
  stage=text('tools/minis-stage.py')
  self.assertIn("get('CFBundleShortVersionString') == args.version",package)
  self.assertIn("all(ext.get(k) == main[k] for k in ('CFBundleVersion', 'CFBundleShortVersionString'))",package)
  self.assertIn("info.get('CFBundleShortVersionString')!=args.version",stage)
  self.assertIn("any(ext.get(key)!=info.get(key) for key in ('CFBundleShortVersionString','CFBundleVersion'))",stage)
 def test_toolchain_duplicate_display_removed_features_stay(self):
  s=text('src/ios/DevelopmentKit/DevelopmentEnvironmentView.swift')
  self.assertNotIn('Section("新项目工具链',s);self.assertNotIn('Section("环境任务")',s)
  for t in ['Section("已安装工具链")','Section("已安装 SDK")','DevelopmentEnvironmentCatalogView(model: model)','DevelopmentEnvironmentImportView(model: model, kind: .toolchain)']:
   self.assertIn(t,s)
  self.assertIn('ToolchainSetDefaultRequest',text('src/ios/DevelopmentKit/DevelopmentEnvironmentDetails.swift'))
 def test_permission_labels_chinese_but_raw_values_unchanged(self):
  s=text('src/ios/Agent/Offload/OffloadPermissionManager.swift')
  for t in ['case bypass = 0','case askOnce = 1','case notAllowed = 2','return "直接允许"','return "每会话询问一次"','return "不允许"','displayLabel: "健康数据"','displayLabel: "剪贴板"']:
   self.assertIn(t,s)
  page=text('src/ios/Views/Settings/OffloadPermissionSettingsView.swift')
  for t in ['Section("隐私")','.navigationTitle("权限")','Button("全部直接允许")']:
   self.assertIn(t,page)
 def test_opacity_persistent_clamped_changes_render_not_original(self):
  s=text('src/ios/Views/Settings/AppearanceSettingsView.swift')
  self.assertEqual(s.count('@AppStorage("chat.background.opacity")'),2)
  self.assertIn('Slider(value: $backgroundOpacity, in: 0...1, step: 0.01)',s)
  body=s.split('struct ChatPhotoBackgroundView',1)[1]
  self.assertIn('.opacity(min(1, max(0, opacity)))',body)
  self.assertIn('ChatColors.background',body)
  self.assertNotIn('write(to:',body)
 def test_confirmation_action_semantics_preserved_glass_individual_buttons(self):
  s=text('src/ios/DevelopmentKit/DevelopmentConfirmationController.swift')
  for t in ['UIVisualEffectView','systemThinMaterial','layer.cornerRadius = 16','UIAccessibility.isReduceTransparencyEnabled','self?.decision(false)','self?.decision(true)','action: allowSession','action: awaitChatAgreement']:
   self.assertIn(t,s)
  self.assertIn('gate.userApprove(items: workingItems)',text('src/ios/Shared/Config/Confirm/ConfigConfirmSheet.swift'))
  self.assertIn('.modifier(MinisProgressGlass(cornerRadius: 16))',text('src/ios/Views/Chat/OffloadPermissionDialog.swift'))
class ListedEmptySessionTests(unittest.TestCase):
 def test_sqlite_empty_reuse_ignores_started_sessions(self):
  db=sqlite3.connect(':memory:');db.executescript('CREATE TABLE sessions(id TEXT PRIMARY KEY,title TEXT,project TEXT); CREATE TABLE messages(session_id TEXT);')
  db.executemany('INSERT INTO sessions VALUES(?,?,?)',[('old','已开始','p1'),('empty','新会话','p1'),('other','新会话','p2')]);db.execute('INSERT INTO messages VALUES("old")')
  rows=db.execute('SELECT id FROM sessions WHERE project=? AND NOT EXISTS(SELECT 1 FROM messages WHERE session_id=sessions.id)',('p1',)).fetchall()
  self.assertEqual(rows,[('empty',)]);db.close()
 def test_creates_real_id_and_persists_before_opening(self):
  body=N.split('func createOrReuseListedEmptyChat',1)[1]
  self.assertLess(body.index('ensureSessionReturningId(placeholder: true)'),body.index('switchToSession(sid)'))
  self.assertIn('ListedEmptyChatGate.creating = true',body)
  self.assertIn('ChatStore.shared.messageCount(sessionId: row.id) == 0',body)
  self.assertIn('workspace.projectID(for: row.id) == projectID',body)
  self.assertIn('row.folderId == folderID',body)
  self.assertIn('vm.initialGroupId = groupID',body)
  self.assertIn('workspace.bind(sessionID: sid, projectID: projectID)',body)
 def test_placeholder_title_does_not_disable_automatic_title(self):
  for n in ['AIChatViewModel+Persistence.swift','AIChatViewModel+TitleGeneration.swift']:
   self.assertIn('!UserDefaults.standard.bool(forKey: "chat.placeholderTitle." + session.id)',text('src/ios/Agent/Chat/'+n))
  self.assertIn('title: placeholder ? "新会话" : nil',text('src/ios/Agent/Chat/AIChatViewModel+Persistence.swift'))
  self.assertIn('removeObject(forKey: "chat.placeholderTitle." + id)',text('src/ios/Agent/Chat/ChatStore+SessionQueries.swift'))
 def test_normal_fab_menu_and_folder_entry_all_use_listed_creation(self):
  s=text('src/ios/Views/ContentView/ContentView+SessionMenu.swift')
  self.assertIn('createOrReuseListedEmptyChat()',s);self.assertIn('createOrReuseListedEmptyChat(groupID: groupId)',s)
  self.assertIn('createOrReuseListedEmptyChat(folderID: folderId)',text('src/ios/Views/ContentView/ContentView+SectionHeaders.swift'))
  self.assertIn('let firstPrompt = workspace.takeFirstPrompt(for: draft)',N)
if __name__=='__main__':unittest.main(verbosity=2)
