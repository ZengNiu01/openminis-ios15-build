"""Portable source contracts and explicit behavior models, NOT Swift/XPC execution.
Actual importer fixtures are SourceArchiveTests.swift and require native harness.
"""
from pathlib import Path
import base64,json,re,unittest
R=Path(__file__).resolve().parents[4]
D=R/'src/ios/DevelopmentKit'
P=R/'DevKit/Apelin/Packages/ApelinKit/Sources'
def read(p):return p.read_text()
class AttachmentNativeBuild(unittest.TestCase):
 def test_tool_optional_input_and_exact_sid(self):
  d=read(R/'src/ios/Agent/Chat/AIChatViewModel+ToolDefinitions.swift')
  h=read(R/'src/ios/Agent/Chat/AIChatViewModel+ConcurrentTools.swift')
  self.assertIn('"input_path": AgentToolParam',d)
  self.assertIn('required: ["tool_title", "operation", "json"]',d)
  self.assertIn('propertyOrdering: ["tool_title", "operation", "json"]',d)
  self.assertIn('normalizedInputPath(toolArgs["input_path"] as? String)',h)
  self.assertIn('DevelopmentNativeInput.open(inputPath, operation: operation',h)
  native=read(D/'DevelopmentNativeInput.swift')
  self.assertIn('static func normalizedInputPath(_ value: String?) -> String?',native)
  self.assertIn('.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty',native)
  self.assertIn('let path = normalizedInputPath(rawPath)',native)
  self.assertIn('case "toolHostCall":',native)
  self.assertIn('DevelopmentToolHostAttachments.slots(fields["input"])',native)
  self.assertIn('slot = slots.first?.index',native)
  self.assertIn('context(for: sid)',h)
 def test_descriptor_validation_precedes_open(self):
  s=read(D/'DevelopmentNativeInput.swift')
  self.assertLess(s.index('switch operation'),s.index('DevelopmentSessionInput.open'))
  for name in ['ToolchainSetupRequest','SDKImportRequest','TransferInspectRequest','TransferImportRequest','SourceArchiveImportRequest']:self.assertIn(name,s)
  self.assertIn('(slot == nil || slot == 0)',s);self.assertIn('(path != nil) == (slot != nil)',s)
  self.assertIn('DevelopmentNativeInput.open',read(D/'MinisDevBridge.swift'))
 def test_input_presence_matrix_model(self):
  def normalized(value):return None if value is None or not value.strip() else value
  self.assertIsNone(normalized(None));self.assertIsNone(normalized(''));self.assertIsNone(normalized('  \t '))
  self.assertEqual(normalized('/var/minis/attachments/a.zip'),'/var/minis/attachments/a.zip')
  for slot,present,allowed in [(None,False,True),(None,True,False),(0,False,False),(0,True,True),(1,True,False),(-1,True,False)]:
   self.assertEqual((slot is None or slot==0) and present==(slot is not None),allowed)
  self.assertTrue((None is None) and (normalized('') is None))
  self.assertFalse((None is None) and (normalized('/tmp/a.zip') is None))
 def test_existing_routed_production_opener_is_reused(self):
  s=read(D/'DevelopmentSessionInput.swift');c=read(D/'DevelopmentInputScope.c')
  for term in ['sid(for: ticket.fsContext) == sid','hostURL(forGuest: "/var/minis/workspace", sid: sid)','hostURL(forGuest: "/var/minis/attachments", sid: sid)','2 * 1024 * 1024 * 1024']:self.assertIn(term,s)
  for term in ['O_NOFOLLOW','st_nlink','maximum_bytes']:self.assertIn(term,c)
 def test_attachment_list_is_message_metadata_only(self):
  s=read(R/'src/ios/Agent/Chat/AIChatViewModel+ConcurrentTools.swift').split('if operation == "attachmentList" {',1)[1].split('} else {\n                let input',1)[0]
  for term in ['messages.reversed()','message.role == .user','message.attachments','meta.path','meta.size','meta.pastedId == nil','rows.count < 200']:self.assertIn(term,s)
  for term in ['FileManager','contentsOfDirectory','Process(','shell_execute','templateID']:self.assertNotIn(term,s)
 def test_protocol_worker_host_and_cli_chain(self):
  for path,terms in [(P/'ApelinProtocol/AppOperation.swift',['case sourceArchiveImport','case .sourceArchiveImport: SourceArchiveImportRequest.self']),
   (P/'ApelinEnvironment/EnvironmentWorker.swift',['startTask(SourceArchiveImportRequest.self','resultInState: true','["sourceArchive": result]']),
   (R/'DevKit/Apelin/Apelind/Dispatch/TransferHandler.swift',['case .sourceArchiveImport:','role: .environment']),
   (D/'DevelopmentRuntime.swift',['case .sourceArchiveImport:','SourceArchiveImportRequest.self','DevelopmentSourceImportBindings.remember','DevelopmentSourceImportBindings.inspect']),
   (D/'MinisDevOffload.m',['@"sourceArchiveImport"']),
   (D/'DevelopmentOperations+Coverage.swift',['.sourceArchiveImport: "source fileName projectName"'])]:
   for term in terms:self.assertIn(term,read(path))
 def test_no_auto_resume(self):
  s=read(R/'DevKit/Apelin/Apelind/Session/TaskResume.swift')
  branch=s.split('request.operation == .sourceArchiveImport',1)[1].split('} else',1)[0]
  self.assertIn('plan.refused',branch);self.assertIn('Never automatically replay',branch)
 def test_native_empty_workspace_is_wrapped_not_fabricated_build(self):
  s=read(P/'ApelinEnvironment/SourceArchiveImport.swift')
  for term in ['ProjectStore(dataFolder: data).createEmpty','appendingPathComponent("Source"','UInt32(RENAME_EXCL)','sourceImportedNeedsBuildConfiguration','TransferTree.collect','Makefile','Package.swift']:self.assertIn(term,s)
  for term in ['Process(','ShellRunner','buildStart(','TransferImportRequest(','templateID','"external":']:self.assertNotIn(term,s)
  self.assertEqual(s.count('renamex_np('),2)
 def test_native_archive_limits_and_snapshot(self):
  s=read(P/'ApelinEnvironment/SourceArchiveImport.swift')
  for term in ['512 << 20','100_000','maximumDepth: 64','info.st_nlink == 1','O_EXCL | O_NOFOLLOW','snapshot.rawValue','before.st_mtimespec','before.st_ctimespec','count <= Self.maximumEntries','detected.count < 1000']:self.assertIn(term,s)
  self.assertIn('lseek(fd, 0, SEEK_SET) == 0',s)
  self.assertLess(s.index('SourceZIPDirectory.validate'),s.index('extractor.extract'))
  self.assertLess(s.index('TransferTree.collect'),s.index('ProjectStore(dataFolder: data).createEmpty'))
 def test_raw_zip_central_local_names_and_nul(self):
  s=read(P/'ApelinEnvironment/SourceZIPDirectory.swift')
  for term in ['!name.contains(0)','0x06054b50','0x02014b50','0x04034b50','ZIP local/central names differ','overlapping ZIP entries','checkExtras','!target.contains(0)','expanded + unpacked <= maximumBytes','count <= maximumEntries']:self.assertIn(term,s)
 def test_strict_source_extractor_does_not_change_sdk_policy(self):
  s=read(P/'ApelinEnvironment/ArchiveExtractor.swift')
  self.assertIn('sourceZIP: Bool = false',s)
  for term in ['try sourceFormat.register(archive)','(!strictSource && status == ARCHIVE_WARN)','archive_entry_hardlink(entry) == nil','fileBytes != size','source archive has an unsafe link target']:self.assertIn(term,s)
  self.assertIn('archive_read_support_filter_none',read(P/'ApelinEnvironment/SourceArchiveFormat.swift'))
 def test_session_binding_is_success_only_and_uses_real_sid(self):
  s=read(D/'DevelopmentSourceImportBindings.swift')
  for term in ['owner["sid"] == sid','batch.state == .succeeded','payload["result"]?["sourceArchive"]','current == (owner["previous"] ?? "") || current == id','bind(sessionID: sid, projectID: id)','store.acceptImported(project)']:self.assertIn(term,s)
  self.assertNotIn('selectedProjectID =',s)
 def test_binding_model_does_not_clobber_newer_choice(self):
  def bind(owner,caller,state,previous,current,result):
   if owner!=caller:return 'refused'
   if state!='succeeded' or result is None:return current
   return result if current in (previous,result) else current
  self.assertEqual(bind('a','b','succeeded','old','old','new'),'refused')
  for state in ['queued','running','failed','cancelled','interrupted']:self.assertEqual(bind('a','a',state,'old','old','new'),'old')
  self.assertEqual(bind('a','a','succeeded','old','old','new'),'new')
  self.assertEqual(bind('a','a','succeeded','old','other','new'),'other')
 def test_prompt_and_all_built_in_mappings(self):
  prompt=read(R/'src/ios/Agent/Chat/AIChatViewModel+SystemPrompt.swift')
  for term in ['input_path','attachmentList','Do NOT run find','sourceArchiveImport','sourceImportedNeedsBuildConfiguration','current Minis model']:self.assertIn(term,prompt)
  entries=json.loads(read(R/'docs/verification/adjustments-20261208/skills-inventory.json'))
  self.assertEqual(len(entries),15)
  compiled=read(D/'MinisApelinSkills.swift')
  for row in entries:
   for term in ['# Minis 执行适配','references/minis-native-usage.md','上游标识（仅用于对照，不是可调用工具）']:self.assertIn(term,row['content'])
   self.assertIn(base64.b64encode(row['content'].encode()).decode(),compiled)
 def test_bound_import_is_host_selected_and_does_not_replace_project(self):
  runtime=read(D/'DevelopmentRuntime.swift')
  self.assertIn('bound.targetProjectID = currentProject',runtime)
  self.assertLess(runtime.index('bound.targetProjectID = currentProject'),runtime.index('try await send(operation, request'))
  self.assertIn('.sourceArchiveImport: "source fileName projectName"',read(D/'DevelopmentOperations+Coverage.swift'))
  native=read(P/'ApelinEnvironment/SourceArchiveImport.swift')
  branch=native.split('if let projectID = request.targetProjectID {',1)[1].split('// Reuse upstream',1)[0]
  self.assertIn('placeInExistingProject',branch)
  self.assertNotIn('createEmpty',branch)
  self.assertIn('renameatx_np(AT_FDCWD, source.path, rootFD, "Source", UInt32(RENAME_EXCL))',native)
  binding=read(D/'DevelopmentSourceImportBindings.swift')
  self.assertIn('"bindingUnchanged": true',binding)
  self.assertIn('previous != id',binding)
  self.assertIn('禁止另建或切换项目',read(D/'MinisApelinSkills.swift') if False else read(R/'tools/update-attachment-native-skills.py'))
 def test_phone_root_confirmation_unchanged(self):
  s=read(D/'DevelopmentOperations.swift')
  for term in ['case .captureScreen, .readUITree, .uiAction, .installPackage, .removePackage, .removeInstalledPackage, .respring: return true','default: return false']:self.assertIn(term,s)
  self.assertNotIn('case .sourceArchiveImport: return true',s)
 def test_environment_status_read_is_not_empty_before_response(self):
  m=read(D/'DevelopmentEnvironmentModel.swift');v=read(D/'DevelopmentEnvironmentView.swift')
  for term in ['hasReadToolchains = false','hasReadToolchains = true','toolchains.defaultID ?? toolchains.toolchains.first?.id']:self.assertIn(term,m)
  self.assertNotIn('Section("新项目工具链 · 安装与默认入口")',v)
  self.assertNotIn('Section("环境任务")',v)
  for entry in ['Section("已安装工具链")','Section("已安装 SDK")','DevelopmentEnvironmentCatalogView(model: model)','DevelopmentEnvironmentImportView(model: model, kind: .toolchain)']:
   self.assertIn(entry,v)
 def test_default_action_direct_and_failure_guidance(self):
  d=read(D/'DevelopmentEnvironmentDetails.swift');n=read(D/'DevelopmentNewProjectView.swift')
  self.assertNotIn('Button("交由 runtime 确认")',d)
  self.assertIn('Button("设为新项目默认")',d)
  self.assertIn('ToolchainSetDefaultRequest(id: record.id)',d)
  for term in ['未取得可用工具链ID','安装或导入','SDK 自动选择兼容','原生详情','修复工具链：安装 / 导入 / 选择新项目默认']:self.assertIn(term,n)
 def test_real_swift_fixture_tests_present_not_claimed_executed(self):
  s=read(R/'DevKit/Apelin/Packages/ApelinKit/Tests/ApelinEnvironmentTests/SourceArchiveTests.swift')
  self.assertGreaterEqual(len(re.findall(r'func test',s)),21)
  for term in ['importer.run','SourceZIPDirectory.validate','XCTAssertThrowsError','Requires the native macOS']:self.assertIn(term,s)
if __name__=='__main__':unittest.main(verbosity=2)
