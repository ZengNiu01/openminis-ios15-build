"""Portable approval control-flow model + production source contracts.
No Swift execution, privileged process, LocalAuthentication or device test.
"""
from pathlib import Path
import unittest
R = Path(__file__).resolve().parents[4]
D = R/'src/ios/DevelopmentKit'
A = R/'DevKit/Apelin'

class Flow:
    def __init__(self):
        self.caller='chat-a'; self.pending={}; self.cursor=0
        self.sent=[]; self.attempted=set(); self.deciding=set()
    def events(self, events, terminal=False):
        for seq,kind,ident,payload in events:
            if seq <= self.cursor: continue
            if kind=='approvalRequested': self.pending[ident]=payload
            if kind=='approvalResolved': self.pending.pop(ident,None)
            self.cursor=seq
        if terminal:self.pending.clear()
    def decide(self, ident, caller='chat-a', decision='approve', card=True,
               owner=True, foreground=True, live=True, session_grant=False,
               post=None, timeout=False):
        if caller!=self.caller or ident in self.attempted or ident in self.deciding:raise PermissionError()
        if ident not in self.pending:raise PermissionError()
        asked=self.pending[ident]
        if decision=='approve':
            # Session grants are intentionally ignored.
            if not card or not foreground or not live:raise PermissionError()
            if asked['root'] and not owner:raise PermissionError()
        if post:post(self)
        if self.pending.get(ident)!=asked or not live:raise PermissionError()
        self.attempted.add(ident)
        self.sent.append((ident,decision,asked['root'] and decision=='approve','once'))
        if timeout:raise TimeoutError()
        self.pending.pop(ident,None)

class ControlFlow(unittest.TestCase):
    def make(self, root=True):
        f=Flow();f.events([(1,'approvalRequested','id',{'root':root,'argv':['irisin-cli','list','--json'],'cwd':'.'})]);return f
    def test_real_root_once(self):
        f=self.make();f.decide('id');self.assertEqual(f.sent,[('id','approve',True,'once')])
        with self.assertRaises(PermissionError):f.decide('id')
    def test_session_grant_never_replaces_root_card(self):
        f=self.make()
        with self.assertRaises(PermissionError):f.decide('id',card=False,session_grant=True)
        self.assertEqual(f.sent,[])
    def test_cross_chat_denied(self):
        f=self.make()
        with self.assertRaises(PermissionError):f.decide('id',caller='chat-b')
        self.assertEqual(f.sent,[])
    def test_fabricated_id_denied(self):
        with self.assertRaises(PermissionError):self.make().decide('invented')
    def test_owner_failure_denied(self):
        f=self.make()
        with self.assertRaises(PermissionError):f.decide('id',owner=False)
        self.assertEqual(f.sent,[])
    def test_background_denied(self):
        with self.assertRaises(PermissionError):self.make().decide('id',foreground=False)
    def test_expired_denied(self):
        with self.assertRaises(PermissionError):self.make().decide('id',live=False)
    def test_deny_has_no_owner_check(self):
        f=self.make();f.decide('id',decision='deny',owner=False,card=False)
        self.assertEqual(f.sent,[('id','deny',False,'once')])
    def test_resolved_while_card_visible(self):
        f=self.make()
        with self.assertRaises(PermissionError):f.decide('id',post=lambda x:x.events([(2,'approvalResolved','id',None)]))
        self.assertEqual(f.sent,[])
    def test_changed_while_card_visible(self):
        f=self.make()
        with self.assertRaises(PermissionError):f.decide('id',post=lambda x:x.events([(2,'approvalRequested','id',{'root':True,'argv':['other']})]))
    def test_replay_cannot_resurrect(self):
        f=self.make();f.events([(2,'approvalResolved','id',None)])
        f.events([(1,'approvalRequested','id',{'root':True})]);self.assertEqual(f.pending,{})
    def test_terminal_clears_pending(self):
        f=self.make();f.events([],terminal=True);self.assertEqual(f.pending,{})
    def test_concurrent_duplicate_denied(self):
        f=self.make();f.deciding.add('id')
        with self.assertRaises(PermissionError):f.decide('id')
    def test_timeout_never_resends(self):
        f=self.make()
        with self.assertRaises(TimeoutError):f.decide('id',timeout=True)
        with self.assertRaises(PermissionError):f.decide('id')
        self.assertEqual(len(f.sent),1)
    def test_mobile_never_claims_owner_verified(self):
        f=self.make(False);f.decide('id',owner=False);self.assertFalse(f.sent[0][2])

class SourceContracts(unittest.TestCase):
    def test_native_discovery_dispatch_and_context(self):
        definitions=(R/'src/ios/Agent/Chat/AIChatViewModel+ToolDefinitions.swift').read_text()
        handler=(R/'src/ios/Agent/Chat/AIChatViewModel+ConcurrentTools.swift').read_text()
        self.assertIn('name: "apelin_native"',definitions);self.assertIn('if MinisDevAccess.enabled',definitions)
        self.assertIn('case "apelin_native":',handler)
        self.assertIn('MinisFsRouter.shared.context(for: sid)',handler)
        self.assertIn('MinisDevRequest(cli: true, fsContext: context)',handler)
    def test_native_schema_and_runtime_permit(self):
        self.assertIn('rows += DevelopmentAgentSessions.schema()', (D/'DevelopmentOperations.swift').read_text())
        runtime=(D/'DevelopmentRuntime.swift').read_text()
        self.assertIn('DevelopmentAgentSessions.shared.execute',runtime)
        self.assertLess(runtime.index('MinisDevCall.$current.withValue'),runtime.index('DevelopmentAgentSessions.shared.execute'))
        self.assertIn('try permit.dispatch(request.operation, enqueue)',(D/'Upstream/DaemonClient.swift').read_text())
    def test_closed_keys_and_owned_session(self):
        s=(D/'DevelopmentAgentSessions.swift').read_text()
        self.assertIn('Set(fields.keys).isSubset(of: Set(allowed))',s)
        self.assertIn('session.caller == ticket.caller',s)
        self.assertIn('approvalMode: permissions.mode',s);self.assertIn('asksBeforeScreen: permissions.asksBeforeScreen',s)
        self.assertNotIn('approvalMode: .confirm',s)
        self.assertIn('let provider: ApelinProtocol.AgentProvider?',s)
        self.assertIn('ApelinProtocol.AgentProvider(rawValue: text)',s)
        schema=s.split('private func owned',1)[0]
        for key in ['"ownerVerified"','"scope"','"asRoot"','"spec"','"sessionID"','"taskID"']:
            self.assertNotIn(key,schema)
    def test_real_event_and_single_use_not_fake_approval(self):
        s=(D/'DevelopmentAgentSessions.swift').read_text()
        self.assertIn('event.kind == "approvalRequested"',s)
        self.assertIn('event.kind == "approvalResolved"',s)
        self.assertIn('event.seq > current.cursor',s)
        self.assertIn('batch.events.count >= 1000',s)
        self.assertIn('sessions[handle]?.pending[id] == asked',s)
        self.assertIn('scope: .once, ownerVerified: ownerVerified',s)
        self.assertNotIn('AgentRunCodeRequest(',s)
        self.assertIn('!session.attempted.contains(id)',s)
        self.assertLess(s.index('sessions[handle]?.attempted.insert(id)'),s.index('try await service.agentApprove'))
    def test_root_card_and_owner_precede_approval(self):
        s=(D/'DevelopmentAgentSessions.swift').read_text()
        card=s.index('DevelopmentApprovalGate.shared.request')
        owner=s.index('DevelopmentRootOwnerCheck.confirm()')
        send=s.index('try await service.agentApprove')
        self.assertLess(card,owner);self.assertLess(owner,send)
        self.assertIn('requiresEveryTime: true',s[card:owner])
        for text in ['Self.confirmationDetail(asked)', 'JSONCoding.encoder(pretty: true).encode(asked)', '具体命令和参数', '工作目录：', '项目目标：']:
            self.assertIn(text,s)
        self.assertIn('RunCodeApproval.rootCommandDetail',s)
        gate=(D/'DevelopmentApprovalGate.swift').read_text()
        self.assertIn('if !requiresEveryTime && (ticket.hasApproval(for: operation) || allowsSession',gate)
        self.assertIn('if !requiresEveryTime, let sid',gate)
        self.assertIn('requiresEveryTime: true',s[card:owner])
        self.assertIn('root所有者验证要求保持前台',s)
    def test_owner_policy_matches_upstream(self):
        s=(D/'DevelopmentRootOwnerCheck.swift').read_text()
        for text in ['.deviceOwnerAuthentication','LAError.errorDomain','LAError.Code.passcodeNotSet.rawValue','return answer && isForeground','catch { return false }','touchIDAuthenticationAllowableReuseDuration = 0']:
            self.assertIn(text,s)
    def test_host_worker_only_and_original_authorizer(self):
        handler=(A/'Apelind/Dispatch/AgentHandler.swift').read_text()
        self.assertIn('case let .worker(.agent, instance) = request.caller, instance == run.sessionID',handler)
        self.assertIn('let identity = try await AgentApprovals.authorize',handler)
        auth=(A/'Apelind/Session/Agent/AgentApprovals.swift').read_text()
        root=auth.split('private static func authorizeRoot',1)[1].split('private static func requireLive',1)[0]
        for t in ['try await requireLive','case let .user(approvalID)','key: RunCodeApproval.rootCommandDetail','approved == run.spec','directoryName(run.workingDirectory)','consume(run.sessionID, approvalID: approvalID)']:
            self.assertIn(t,root)
        self.assertIn('!isRootRequest(asked)',auth)
        self.assertIn('approve.ownerVerified != true',auth)
    def test_ordinary_tasks_remain_confirmation_free(self):
        s=(D/'DevelopmentOperations.swift').read_text().split('static func needsApproval',1)[1].split('static let files',1)[0]
        for op in ['buildStart','projectCreate','gitPush','toolchainSetup','sdkImport']:self.assertNotIn('.'+op,s)
        for op in ['captureScreen','readUITree','uiAction','installPackage','removePackage','respring']:self.assertIn('.'+op,s)
    def test_namespace_and_bootstrap_preserved(self):
        s=(D/'Upstream/AppProtocol.swift').read_text()
        self.assertIn('com.zengniu.minis.devkit.service',s)
        self.assertIn('/Applications/ZengniuMinis.app/ZengniuMinis',s)
        runner=(A/'Apelind/Session/Agent/AgentRunCode.swift').read_text()
        self.assertIn('asMobile: !asRoot',runner);self.assertIn('HOME=\\(asRoot ? rootHome : home)',runner)
        self.assertIn('POSIX_SPAWN_CLOEXEC_DEFAULT',runner)
    def test_irisin_fixed_source_evidence(self):
        e=R/'docs/verification/root-integration-20261209/irisin-upstream'
        self.assertIn('guard getuid() == 0, geteuid() == 0',(e/'IrisinCLI/Context.swift').read_text())
        self.assertIn('Transactions run in Irisin\'s helper',(e/'IrisinCLI/IrisinCLI.swift').read_text())
        self.assertIn('39242846e35fb60740a6fb3a3940dd24bb9769c3',(e/'provenance.json').read_text())

if __name__=='__main__':unittest.main(verbosity=2)
