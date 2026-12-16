"""Project creation/loading source and state contracts; no SwiftUI/device run."""
from pathlib import Path
import unittest,json
R=Path(__file__).resolve().parents[4];D=R/'src/ios/DevelopmentKit'
class Creation(unittest.TestCase):
 def test_catalog_read_never_locks_dismiss(self):
  s=(D/'DevelopmentNewProjectView.swift').read_text();load=s.split('private func load()',1)[1].split('private func create()',1)[0]
  self.assertIn('catalogLoading = true',load);self.assertNotIn('working = true',load)
  self.assertIn('.interactiveDismissDisabled(working)',s);self.assertIn('Button("取消") { dismiss() }.disabled(working)',s)
  self.assertIn('catch is CancellationError',load)
 def test_create_guard_and_stage(self):
  s=(D/'DevelopmentNewProjectView.swift').read_text()
  for t in ['!working, !catalogLoading, !invalidName','working = true; problem = nil; phase = "正在创建项目…"','项目已创建，正在刷新项目列表','defer { working = false }']:self.assertIn(t,s)
 def test_structured_camel_case_parameters(self):
  s=(D/'DevelopmentNewProjectView.swift').read_text()
  for t in ['"bundleIDList"','"executableList"','"architectureMap"','parameter.kind.lowercased().contains("list")','参数 \\(parameter.name)（\\(parameter.kind)）需要有效 JSON']:self.assertIn(t,s)
 def test_defaults_still_omitted(self):
  s=(D/'DevelopmentNewProjectView.swift').read_text()
  self.assertIn('if text == initialText { continue }',s)
  self.assertIn('if text.isEmpty, parameter.defaultValue == nil { continue }',s)
  count=0
  for p in (R/'DevKit/Apelin/Extensions/Development').glob('*/manifest.json'):
   for t in json.loads(p.read_text())['templates']:
    count+=1
    values={x['name']:x.get('default') for x in t.get('parameters',[]) if 'default' in x}
    submitted={k:v for k,v in values.items() if v!=next(x['default'] for x in t['parameters'] if x['name']==k)}
    self.assertEqual(submitted,{})
  self.assertEqual(count,6)
 def test_name_limit_matches_template_not_workspace(self):
  s=(D/'DevelopmentNewProjectView.swift').read_text();self.assertIn('!isWorkspace && projectName.count > 64',s)
 def test_visible_error_and_request_id(self):
  s=(D/'DevelopmentNewProjectView.swift').read_text();self.assertIn('.alert("无法创建项目"',s);self.assertIn('Section("操作未完成")',s)
  api=(D/'DevelopmentAPI.swift').read_text();self.assertIn('details["request_id"] = requestID',api);self.assertIn('details["reason"] = reason',api);self.assertIn('请求 ID：',api)
 def test_real_environment_gate_kept(self):
  store=(R/'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinProject/Project/ProjectStore.swift').read_text()
  for t in ['registry.defaultToolchainID()','No toolchain is set up. Set up a toolchain first.','No SDK is available. Import an SDK first.','resolved["toolchainDigest"] == nil','resolved["sdkDigest"] == nil']:self.assertIn(t,store)
  ui=(D/'DevelopmentNewProjectView.swift').read_text();self.assertIn('failure.message == "No toolchain is set up.',ui);self.assertIn('独立 Apelin 的登记不会自动共享',ui)
 def test_success_response_preserved_if_refresh_fails(self):
  s=(D/'DevelopmentNewProjectView.swift').read_text();self.assertIn('workspace.acceptCreated(project)',s)
  store=(D/'DevelopmentWorkspaceStore.swift').read_text();self.assertIn('func acceptCreated(_ project: DevelopmentProject)',store);self.assertIn('else { projects.append(project) }',store)
 def test_create_callback_after_view_disappears_once(self):
  s=(D/'DevelopmentNewProjectView.swift').read_text();self.assertIn('completedProject = project; completedPrompt = prompt',s)
  b=s.split('.onDisappear {',1)[1].split('private func kindTitle',1)[0]
  self.assertIn('guard let project = completedProject',b);self.assertLess(b.index('completedProject = nil'),b.index('onCreated?(project, prompt)'))
  self.assertNotIn('DispatchQueue.main.async { onCreated?',s)
 def test_chat_menu_immediate_cancellable_loading(self):
  s=(D/'DevelopmentNavigation.swift').read_text()
  begin=s.index('if requested != "fila"');wait=s.index('await workspace.reload()',begin)
  self.assertLess(s.index('showing = true',begin),wait)
  self.assertIn('routeGeneration == generation',s);self.assertIn('onDismiss: {\n                routeGeneration = UUID()',s)
  self.assertIn('项目读取失败，尚不能确认目标是否存在。',s)
if __name__=='__main__':unittest.main(verbosity=2)
