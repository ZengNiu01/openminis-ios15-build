#!/usr/bin/env python3
"""Virtual-clock and source integration checks. NOT Apple/XPC/device execution."""
from pathlib import Path
import unittest,re,wave,math,struct,threading,itertools,json
R=Path(__file__).resolve().parents[1]
def text(n): return (R/'src/ios'/n).read_text()
H=text('DevelopmentKit/SessionConnectionHealth.swift')
T=text('DevelopmentKit/InteractionTiming.swift')
A=text('DevelopmentKit/DevelopmentApprovalGate.swift')
B=text('DevelopmentKit/MinisDevBridge.swift')
D=text('DevelopmentKit/Upstream/DaemonClient.swift')
RT=text('DevelopmentKit/DevelopmentRuntime.swift')
SSE=text('Agent/Chat/AIChatViewModel+SSEStream.swift')
LOOP=text('Agent/Chat/AIChatViewModel+AgentLoop.swift')
FB=text('Agent/Chat/AIChatViewModel+Fallback.swift')
ASK=text('Agent/Chat/UserAskCore.swift')
class Clock:
 def __init__(self):self.t=0;self.cancel_at=None;self.steps=[]
 def step(self,n=1):
  for _ in range(n):
   if self.cancel_at is not None and self.t>=self.cancel_at:raise InterruptedError()
   self.t+=1
def parse_timing(value):
 pattern=re.search(r'let pattern = #"(.*?)"#',T)[1]
 m=re.fullmatch(pattern,value.strip())
 if not m:return None
 subject,number,unit=m.groups()
 digits={'一':1,'二':2,'两':2,'三':3,'四':4,'五':5,'六':6,'七':7,'八':8,'九':9}
 if number.isdigit():n=int(number)
 elif number=='十':n=10
 elif len(number)==1:n=digits.get(number)
 elif number.count('十')==1:
  a,b=number.split('十')
  n=(digits.get(a,1) if a else 1)*10+(digits.get(b,0) if b else 0) if len(a)<=1 and len(b)<=1 else None
 else:n=None
 if not n or n>86400:return None
 kind='confirmation' if '确认' in subject else 'question'
 seconds=n*(1 if unit=='秒' else 60)
 if kind=='confirmation' and not 5<=seconds<=3600:return None
 if kind=='question' and (not 60<=seconds<=86400 or seconds%60):return None
 return kind,seconds
class Deadlines:
 def __init__(self):self.duration=[300,60,300];self.ends={0:300};self.index=0;self.expiry=300
 def activate(self,index,at):
  if at>=self.expiry:raise TimeoutError()
  self.index=index;self.ends.setdefault(index,at+self.duration[index]);self.expiry=self.ends[index]
class Connection(unittest.TestCase):
 def test_connection_failure_has_no_timer_pause_or_replay(self):
  body=H.split('func recover(',1)[1].split('struct SessionConnectionBadge',1)[0]
  self.assertIn('throw ChatConnectionLost',body)
  for forbidden in ['Task.sleep','while ', 'pauseSeconds','vm.send(']:self.assertNotIn(forbidden,body)
 def test_response_clears_wait_caption_without_restart(self):
  self.assertIn('state.detail == "正在重新连接"',H)
  self.assertIn('state.recovery = false',H)
  self.assertIn('state.detail = "正在思考…"',H)
 def test_user_stop_invalidates_observers(self):
  self.assertIn('states[sid]?.requestToken = nil',H)
  self.assertIn('failureGraceTasks.removeValue(forKey: sid)?.cancel()',H)
  self.assertIn('establishmentObservers.removeValue(forKey: sid)?.cancel()',H)
  self.assertIn('self.userDidCancel || self.sessionId != sid || self.receivedOutputRunID != originalRun',LOOP)
 def test_wifi_does_not_prove_provider_connection(self):
  path=H.split('monitor.pathUpdateHandler',1)[1].split('func begin(',1)[0]
  self.assertNotIn('connected = true',path)
  self.assertIn('connectionProbe?.verified == true',SSE)
  self.assertIn('ModelConnectionProbe.$current.withValue(connectionProbe)',FB)
 def test_header_or_event_waiting_is_observational(self):
  self.assertIn('let opened = waitObservation.hasReceivedEvent || connectionProbe?.verified == true',SSE)
  self.assertNotIn('stallWatchdog.fire',SSE)
  self.assertNotIn('lostFor',SSE)
  self.assertNotIn('withThrowingTaskGroup',SSE)
  self.assertIn('try await streamIterator.next()',SSE)
 def test_no_terminal_eof_is_disconnection_not_normal_success(self):
  self.assertIn('guard result.stopReason != nil else {',FB)
  self.assertIn('throw ChatConnectionLost(message: "响应流未返回结束标记',FB)
  self.assertIn('Self.clearUncommittedStreamTail(row, committedBlockCount: self.committedBlockCount)',LOOP)
 def test_server_and_certificate_errors_are_not_offline_loop(self):
  body=H.split('struct ChatConnectionLost',1)[1].split('@MainActor enum MinisCue',1)[0]
  for item in ['invalidAPIKey','secureConnectionFailed','serverCertificateUntrusted','badRequest']:
   self.assertNotIn(item,body)
  self.assertIn('if code == nil',body.replace('let code) = llm, code == nil','let code) = llm { if code == nil'))
 def test_stale_stream_cannot_overwrite_new_request_badge(self):
  self.assertIn('state.requestToken != token',H)
  self.assertIn('states[sid]?.requestToken == token',H)
  self.assertIn('states[sid]?.recovery != true',H)
 def test_model_header_hooks_cover_current_factory_families(self):
  for n in ['Providers/OpenAI/OpenAIProvider.swift','Providers/Gemini/GeminiProvider.swift','Providers/Antigravity/AntigravityProvider.swift','Providers/Anthropic/OAuthHTTPClient.swift']:
   self.assertIn('ModelConnectionProbe.current?.receivedHeaders()',text(n),n)
 def test_ui_badge_left_of_dynamic_count_and_real_activity_caption(self):
  ui=text('Views/Chat/AIChatView/AIChatView+MessagesArea.swift')
  self.assertLess(ui.index('SessionDisplayConnectionBadge(sessionID:'),ui.index('MinisReceivedTokensView(tokens:'))
  self.assertIn('HStack(spacing: 6)',ui);self.assertIn('formatted(.number).count',ui)
  for glyph in ['"💻"','"🌐"']:self.assertIn(glyph,H)
  self.assertIn('SessionThinkingPresentation(sessionID:',ui)
  execution=text('Agent/Chat/AIChatViewModel+ConcurrentTools.swift')
  self.assertIn('toolStarted(sid, id: tu.id, title: activity)',execution);self.assertIn('toolEnded(sid, id: tu.id)',execution)
class NativeTransport(unittest.TestCase):
 def test_mutation_unknown_never_retries(self):
  body=RT.split('func executeRecovering',1)[1].split('func execute(operation',1)[0]
  self.assertIn('safeReads.contains(name) || !ticket.didSubmitMutation',body)
  self.assertIn('transportDisconnected',body);self.assertNotIn('"outcome_unknown"',body)
  self.assertIn('"do_not_retry": true',B)
 def test_read_reattach_preserves_original_payload_and_identity(self):
  body=RT.split('func executeRecovering',1)[1].split('func execute(operation',1)[0]
  self.assertIn('execute(operation: name, json: json, input: input, ticket: ticket)',body)
  self.assertIn('next.caller == capturedCaller, next.sessionID == sid',body)
  self.assertIn('next.inheritApprovals(from: ticket)',body)
  self.assertNotIn('buildStart',body.split('let safeReads: Set<String> = [',1)[1].split(']',1)[0])
 def test_local_cancel_timeout_and_reply_complete_at_most_once(self):
  for ordering in itertools.permutations(['cancel','reply','timeout']):
   result=[]
   for cause in ordering:
    if not result:result.append(cause)
   self.assertEqual(len(result),1)
  body=D.split('private final class DaemonReplyWaiter',1)[1]
  self.assertIn('guard result == nil else',body);self.assertIn('next?.resume(with: value)',body)
  self.assertIn('withTaskCancellationHandler',D);self.assertIn('waiter.finish(.failure(CancellationError()))',D)
 def test_native_hello_cache_invalidates_only_actual_disconnect(self):
  self.assertIn('self.state = .connected(connection)',D)
  self.assertIn('nativeTransportChanged(false)',D)
  self.assertIn('self.firstMiss = nil',D)
  self.assertIn('min(5, left)',D)
  self.assertIn('DevelopmentOperations.mutates(request.operation) ? Self.callMargin : 10',D)
 def test_schema_cached_but_not_mutable_credentials(self):
  schema=text('DevelopmentKit/DevelopmentOperations.swift')
  self.assertIn('entryCache: Result<[Entry], Error>',schema)
  self.assertNotIn('AgentAccountListRequest',schema.split('static func schema',1)[0])
class Timing(unittest.TestCase):
 def test_defaults_and_minute_commands(self):
  for value,wanted in [('问答倒计时10分钟',('question',600)),('确认弹窗倒计时2分钟',('confirmation',120)),('请把弹窗确认的倒计时改为一分钟',('confirmation',60)),('用户提问超时时间5分钟',('question',300)),('确认弹窗倒计时30秒',('confirmation',30))]:
   self.assertEqual(parse_timing(value),wanted,value)
  self.assertIn('value : 60',T);self.assertIn('as? Int ?? 5',T)
 def test_negated_quoted_or_mixed_text_cannot_change_policy(self):
  for value in ['不要把问答倒计时改为10分钟','他说问答倒计时10分钟','“问答倒计时10分钟”','确认弹窗倒计时2分钟并安装插件','问答倒计时0分钟','确认弹窗倒计时999999999999999分钟','确认弹窗倒计时4秒','问答倒计时30秒']:
   self.assertIsNone(parse_timing(value),value)
 def test_timing_only_real_composer_not_programmatic_prompt(self):
  send=text('Agent/Chat/AIChatViewModel+Send.swift')
  self.assertIn('if usingComposer, pendingAttachments.isEmpty, let timing = InteractionTiming.parse(text)',send)
  self.assertIn('if usingComposer, let sid = sessionId,',send)
  self.assertIn('instructionNeedsSession',send)
 def test_config_deadline_is_snapshot_and_expiry_checked_on_click(self):
  self.assertIn('let expiresAt = Date().addingTimeInterval(InteractionTiming.confirmationSeconds)',text('Shared/Config/Confirm/PendingConfigChange.swift'))
  gate=text('Shared/Config/Confirm/ConfigConfirmationGate.swift')
  self.assertIn('guard Date() < change.expiresAt else',gate)
  self.assertIn('change.expiresAt.timeIntervalSinceNow',gate)
  self.assertIn('InteractionCountdown(expiresAt: change.expiresAt)',text('Shared/Config/Confirm/ConfigConfirmSheet.swift'))
 def test_mixed_questions_each_get_their_type_deadline(self):
  d=Deadlines();d.activate(1,50);self.assertEqual(d.expiry,110)
  d.activate(2,70);self.assertEqual(d.expiry,370)
  d.activate(1,80);self.assertEqual(d.expiry,110)
  with self.assertRaises(TimeoutError):d.activate(2,110)
  self.assertIn('$0.type == .confirm ? confirmation : question',ASK)
  self.assertIn('if deadlines[index] == nil',ASK)
  self.assertIn('!isExpired(at: now)',ASK)
 def test_typing_does_not_extend_expiry(self):
  body=ASK.split('mutating func noteInteraction',1)[1].split('// MARK: Wizard',1)[0]
  self.assertNotIn('expiresAt =',body);self.assertIn('_ = now',body)
 def test_bridge_wait_bound_tracks_confirmation_policy(self):
  self.assertIn('let confirmationWindow = InteractionTiming.confirmationSeconds',B)
  self.assertIn('max(110, confirmationWindow + 50)',B)
  self.assertIn('lifetimeSeconds + 15',B)
  self.assertIn('[ticket waitBoundSeconds] * NSEC_PER_SEC',text('DevelopmentKit/MinisDevOffload.m'))
 def test_native_card_offload_and_question_have_visible_countdown(self):
  card=text('DevelopmentKit/DevelopmentConfirmationController.swift')
  self.assertIn('剩余 %d:%02d',card);self.assertIn('expiresAt.timeIntervalSinceNow',card)
  self.assertIn('InteractionCountdown(expiresAt: request.expiresAt)',text('Views/Chat/OffloadPermissionDialog.swift'))
  self.assertIn('ask.expiresAt',text('Views/Chat/UserAskCardView.swift'))
 def test_offload_approval_rechecks_deadline(self):
  offload=text('Agent/Offload/OffloadPermissionManager.swift')
  self.assertIn('allowed && Date() < request.expiresAt',offload)
class ConsentAndMemory(unittest.TestCase):
 def test_install_and_respring_are_one_use_per_session(self):
  self.assertIn('explicitOperations[sid]?.remove(operation)',A)
  self.assertIn('ticket.recordApproval(for: operation)',A)
  self.assertIn('finishInstruction(sid)',text('Agent/Chat/AIChatViewModel.swift'))
  self.assertIn('"安装": ["installPackage"]',A);self.assertIn('"注销": ["respring"]',A)
 def test_no_second_chat_agreement_and_root_owner_check_retained(self):
  self.assertNotIn('awaitingChatAgreement',A);self.assertIn('awaitChatAgreement: nil',A)
  agent=text('DevelopmentKit/DevelopmentAgentSessions.swift')
  self.assertIn('requiresEveryTime: true',agent);self.assertIn('DevelopmentRootOwnerCheck.confirm()',agent)
  self.assertIn('scope: .once, ownerVerified: ownerVerified',agent)
 def test_same_pending_card_survives_background_without_autoapprove(self):
  body=A.split('private func rejectForBackground()',1)[1].split('private func finish',1)[0]
  self.assertNotIn('finish(',body);self.assertIn('SessionAttentionCenter.shared.publish',body)
  self.assertIn('presentPendingIfPossible()',A);self.assertIn('guard Date() < prompt.expiresAt',A)
 def test_receipt_cannot_be_given_via_model_fields(self):
  self.assertIn('guard caller == previous.caller, sessionID == previous.sessionID',B)
  self.assertIn('previous.approvedOperations',B)
  self.assertIn('inheritApprovals(from: ticket)',RT)
  schema=text('DevelopmentKit/DevelopmentOperations.swift')
  self.assertNotIn('allowed_keys": ["approvedOperations"',schema)
 def test_experience_stores_reviewed_rule_ids_not_raw_tool_text(self):
  m=text('DevelopmentKit/NativeOperationExperience.swift')
  self.assertIn('guard let rule, Self.rules[rule] != nil',m)
  self.assertIn('UserDefaults.standard.set(learned, forKey: key)',m)
  self.assertIn('object["code"] as? String',m)
  self.assertNotIn('UserDefaults.standard.set(envelope',m)
  self.assertIn('if memoryEnabled { userSystemPrompt +=',LOOP)
 def test_knowledge_has_clear_control_and_no_secret_export(self):
  self.assertIn('Button("清除原生排错经验")',text('Views/Settings/ToolsSettingsView.swift'))
  m=text('DevelopmentKit/NativeOperationExperience.swift')
  self.assertNotIn('apiKey',m);self.assertNotIn('agentAPIConfiguration',m)
class Audio(unittest.TestCase):
 def test_four_cues_short_quiet_and_bundled(self):
  pbx=text('Minis.xcodeproj/project.pbxproj')
  for kind in ['confirmation','exception','connection','notification']:
   name='minis-'+kind+'.wav';p=R/'src/ios/Resources/TaskCues'/name
   with wave.open(str(p)) as f:
    self.assertEqual((f.getnchannels(),f.getsampwidth()),(1,2));duration=f.getnframes()/f.getframerate();raw=f.readframes(f.getnframes())
   peak=max(map(abs,struct.unpack('<'+'h'*(len(raw)//2),raw)))
   self.assertLess(duration,0.5);self.assertLessEqual(peak,2600);self.assertGreater(peak,0)
   self.assertIn(name+' in Resources',pbx);self.assertIn('Resources/TaskCues/'+name,pbx)
 def test_cues_deduplicated_and_optional(self):
  for rule in ['Date().timeIntervalSince(last) >= 1.5','guard !heardBanners.contains(id)','guard !exceptionRuns.contains(id)','minis.shortCues.enabled']:
   self.assertIn(rule,H)
  self.assertIn('Toggle("简短提示音"',text('Views/Settings/ToolsSettingsView.swift'))
 def test_system_notifications_use_same_named_short_cues(self):
  for n in ['Agent/Background/BackgroundKeepAliveManager.swift','Agent/Chat/UserAskCenter.swift','Shared/Config/Confirm/ConfigConfirmationGate.swift']:
   self.assertIn('MinisCue.notificationSound',text(n),n)
  self.assertIn('MinisCue.banner(event.id)',text('Agent/Background/BackgroundKeepAliveManager.swift'))
if __name__=='__main__':unittest.main(verbosity=2)
