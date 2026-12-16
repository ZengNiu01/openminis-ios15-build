#!/usr/bin/env python3
"""1.15.13 source contracts + virtual clock; no Apple SDK/device claim."""
from pathlib import Path
import unittest
from tree_sitter import Language, Parser
import tree_sitter_swift
R = Path(__file__).resolve().parents[1]
def source(name): return (R / 'src/ios' / name).read_text()
H = source('DevelopmentKit/SessionConnectionHealth.swift')
S = source('Agent/Chat/AIChatViewModel+SSEStream.swift')
F = source('Agent/Chat/AIChatViewModel+Fallback.swift')
class Connectivity13(unittest.TestCase):
 def test_no_ten_second_abort_or_route_abort(self):
  self.assertNotIn('10_000_000_000', F)
  self.assertNotIn('lostFor', S)
  self.assertNotIn('routeUnavailableSince', S)
  self.assertNotIn('!opened ? 10.0', S)
  self.assertNotIn('按10秒检测', H)
 def test_establishment_has_no_deadline_race(self):
  body=F.split('let connectionProbe = ModelConnectionProbe()',1)[1].split('state.didOpen(request)',1)[0]
  self.assertNotIn('Task.sleep',body)
  self.assertNotIn('withThrowingTaskGroup',body)
  self.assertIn('ModelConnectionProbe.$current.withValue(connectionProbe)',body)
 def test_verified_thinking_is_never_health_cancelled(self):
  self.assertNotIn('stallWatchdog.fire',S)
  self.assertNotIn('withThrowingTaskGroup',S)
  self.assertNotIn('throw ChatConnectionLost',S)
  self.assertIn('try await streamIterator.next()',S)
  self.assertIn('waitObservation.hasReceivedEvent || connectionProbe?.verified == true',S)
 def test_real_error_returns_without_pause_or_replay(self):
  body=H.split('func recover(',1)[1].split('\n}\n\nstruct SessionConnectionBadge',1)[0]
  self.assertIn('throw ChatConnectionLost',body)
  for forbidden in ['Task.sleep','while ','.send(','pauseSeconds','connected = false','detail =']:
   self.assertNotIn(forbidden,body)
 def test_sixty_seconds_is_only_a_caption_threshold(self):
  body=H.split('func waiting(',1)[1].split('func recover(',1)[0]
  self.assertIn('max(60, timing.waitSeconds)',body)
  self.assertIn('state.detail = "正在重新连接"',body)
  for forbidden in ['throw ','cancel(','recovery = true','connected = false','Task.sleep','pauseSeconds']:
   self.assertNotIn(forbidden,body)
  self.assertIn('正在思考…',H)
  self.assertNotIn('pauseAt',H)
 def test_route_observer_is_advisory_and_tool_safe(self):
  path=H.split('monitor.pathUpdateHandler',1)[1].split('func begin(',1)[0]
  self.assertNotIn('connected = false', path)
  self.assertNotIn('modelConnected = false', path)
  self.assertIn('ConnectionRetryTiming.feedbackGraceSeconds',path)
  self.assertIn('state.activeTools.isEmpty',path)
  self.assertNotIn('UIAlert', H)
 def test_old_requests_cannot_update_health_after_stop(self):
  self.assertIn('if let token, state.requestToken != token { return }',H)
  self.assertIn('states[sid]?.requestToken == token', H)
  self.assertIn('states[sid]?.requestToken = nil', H)
  self.assertIn('token: connectionProbe?.token', S)
  self.assertIn('failureGraceTasks.removeValue(forKey: sid)?.cancel()', H)
  self.assertIn('establishmentObservers.removeValue(forKey: sid)?.cancel()', H)
 def test_native_mutation_guard_remains(self):
  native=source('DevelopmentKit/DevelopmentRuntime.swift')
  self.assertIn('safeReads.contains(name) || !ticket.didSubmitMutation',native)
  self.assertIn('next.inheritApprovals(from: ticket)',native)
 def test_swift_syntax(self):
  p=Parser(Language(tree_sitter_swift.language()))
  for file in ['DevelopmentKit/SessionConnectionHealth.swift','Agent/Chat/AIChatViewModel+Fallback.swift','Agent/Chat/AIChatViewModel+SSEStream.swift']:
   tree=p.parse(source(file).encode());stack=[tree.root_node];errors=[]
   while stack:
    node=stack.pop()
    if node.type=='ERROR' or node.is_missing: errors.append((node.start_point, node.text[:100]))
    stack.extend(node.children)
   self.assertEqual(errors,[],file)
if __name__=='__main__': unittest.main(verbosity=2)
