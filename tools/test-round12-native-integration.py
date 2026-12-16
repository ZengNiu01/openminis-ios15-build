"""Source contracts plus policy/state-machine reference checks; no Apple execution."""
from pathlib import Path
import unittest,re,json,base64
R=Path(__file__).resolve().parents[1];D=R/'src/ios/DevelopmentKit';H=R/'DevKit/Apelin/Apelind';P=R/'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinProtocol'
def read(p):return p.read_text()
class Integration(unittest.TestCase):
 def test_zero_native_accounts_do_not_gate_execution(self):
  for p in [D/'DevelopmentNativeExecution.swift',H/'Session/Agent/NativeExecution.swift']:
   s=read(p)
   for term in ['AgentAccountListRequest','selectProvider','agentOpen(','AgentModelListRequest']:self.assertNotIn(term,s)
  runtime=read(D/'DevelopmentRuntime.swift')
  self.assertLess(runtime.index('DevelopmentNativeExecution.names.contains'),runtime.index('DevelopmentAgentSessions.names.contains'))
 def test_saved_modes_match_upstream_root_matrix(self):
  policy=read(D/'DevelopmentNativeExecution.swift');host=read(H/'Session/Agent/NativeExecution.swift')
  self.assertIn('run.asRoot && permissions.mode != .full',policy)
  self.assertIn('DevelopmentRootOwnerCheck.confirm()',policy)
  self.assertIn('run.permissionMode == .full || (run.operationConfirmed && run.ownerVerified)',host)
  for mode in ['confirm','relaxed','full']:
   for root in [False,True]:
    consent=mode=='confirm' or (root and mode!='full')
    owner=root and mode!='full'
    self.assertEqual((consent,owner),{('confirm',False):(True,False),('confirm',True):(True,True),('relaxed',False):(False,False),('relaxed',True):(True,True),('full',False):(False,False),('full',True):(False,False)}[mode,root])
 def test_screen_consent_is_independent(self):
  s=read(D/'DevelopmentNativeExecution.swift');self.assertIn('permissions.asksBeforeScreen && ScreenConsent.usesScreen(run.spec)',s)
  s=read(D/'DevelopmentApprovalGate.swift');self.assertLess(s.index('permissions.asksBeforeScreen'),s.index('permissions.mode == .full'))
 def test_host_fields_not_model_fields(self):
  s=read(D/'DevelopmentNativeExecution.swift');allowed=s.split('case "nativeRunStart": allowed = ',1)[1].split('\n',1)[0]
  for k in ['callerSessionID','permissionMode','ownerVerified','operationConfirmed']:self.assertNotIn(k,allowed)
  self.assertIn('Set(fields.keys).isSubset(of: allowed)',s)
 def test_execute_dedupe_and_no_replay(self):
  s=read(H/'Session/Agent/NativeExecution.swift')
  for term in ['.sortedKeys','fingerprint','record.resume?["executionID"]','"neverReplay": .bool(true)','record.resume?["callerSessionID"]']:self.assertIn(term,s)
  self.assertLess(s.index('registry.setResume'),s.index('AgentRunCode.run('))
  self.assertNotIn('resumers[.nativeRun]',read(H/'Session/SessionHost.swift'))
 def test_external_package_removal_real_state(self):
  s=read(H/'Session/Install/InstallBridge.swift');branch=s.split('func removeInstalled(',1)[1].split('private func runDeviceRemoval',1)[0]
  for term in ['current.version == request.expectedVersion','ManagedPackagePolicy.isReserved','registry.setResume','transactionID']:self.assertIn(term,branch)
  self.assertNotIn('RemovePackageRequest',branch)
  follow=s.split('private func runDeviceRemoval',1)[1].split('// MARK: Install',1)[0]
  for term in ['packages.installedPackages()[id]?.isInstalled','respringPerformed','observedAmbiguousSubmission','outcome_unknown']:self.assertIn(term,follow)
  self.assertIn('plan: plan, submit: false',s)
 def test_install_attachment_uses_only_checked_staging(self):
  s=read(H/'Session/Install/InstallBridge.swift')
  self.assertIn('stage(from: source, to: staged, descriptor: input)',s)
  self.assertIn('request.artifactID == "input"',s)
  self.assertIn('after.st_ctimespec.tv_nsec == metadata.st_ctimespec.tv_nsec',s)
  self.assertNotIn('copyItem',read(D/'DevelopmentNativeInput.swift')+read(D/'DevelopmentSessionInput.swift'))
 def test_file_read_wire_and_whitelist(self):
  s=read(P/'AppOperation.swift')
  for term in ['case nativeFileRead','case .nativeFileRead: NativeFileReadRequest.self']:self.assertIn(term,s)
  self.assertIn('.nativeFileRead: "input offset length encoding"',read(D/'DevelopmentOperations+Coverage.swift'))
  self.assertIn('case .nativeFileRead:',read(D/'DevelopmentRuntime.swift'))
 def test_no_modal_connection_alert(self):
  s=read(D/'SessionConnectionHealth.swift').split('private func announce(',1)[1].split('@MainActor',1)[0]
  self.assertIn('MinisCue.play(.connection)',s);self.assertIn('kind: "connection"',s);self.assertNotIn('UIAlertController(',s)
  bg=read(R/'src/ios/Agent/Background/BackgroundKeepAliveManager.swift')
  self.assertIn('$0.kind == "connection"',bg)
 def test_one_status_owner_measured_above_preview(self):
  footer=read(R/'src/ios/Agent/MessageList/CollectionViewMessageListV3/Cells/BridgedAssistantFooterV3.swift')
  self.assertNotIn('SessionExecutionCaption(',footer)
  area=read(R/'src/ios/Views/Chat/AIChatView/AIChatView+MessagesArea.swift')
  self.assertNotIn('.offset(y: 14)',area);self.assertLess(area.index('SessionExecutionCaption('),area.index('FloatingToolBar('))
  self.assertIn('VStack(spacing: 0) { floatingToolPreview }',read(R/'src/ios/Views/Chat/AIChatView/AIChatView.swift'))
 def test_all_skills_have_updated_routing(self):
  s=read(D/'MinisApelinSkills.swift');blocks=re.findall(r'Entry\(name: "([^"]+)", content: decode\("([A-Za-z0-9+/=]+)"\)',s)
  self.assertEqual(len(blocks),15)
  for name,b in blocks:
   t=base64.b64decode(b).decode()
   for term in ['nativeRunStart','nativeFileRead','installedPackageList','agent.permissionMode']:self.assertIn(term,t,name)
   self.assertNotIn('apelinAgentOpen/Attach/Decide',t,name)
 def test_all_77_upstream_tools_audited(self):
  j=json.loads(read(R/'docs/verification/round12-20261212/capability-audit.json'))
  self.assertEqual(j['upstreamToolCount'],77);self.assertTrue(j['allUpstreamToolsMapped']);self.assertFalse(j['deviceTested'])
if __name__=='__main__':unittest.main(verbosity=2)
