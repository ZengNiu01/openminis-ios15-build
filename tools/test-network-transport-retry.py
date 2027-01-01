#!/usr/bin/env python3
"""Transport retry regression: virtual clock + source contracts; no Swift execution."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
CHAT = ROOT / "src/ios/Agent/Chat"
LOOP = (CHAT / "AIChatViewModel+AgentLoop.swift").read_text()
FALLBACK = (CHAT / "AIChatViewModel+Fallback.swift").read_text()
HEALTH = (ROOT / "src/ios/DevelopmentKit/SessionConnectionHealth.swift").read_text()
DELAYS = [int(x) for x in re.search(r"static let delays = \[([^]]+)\]", FALLBACK)[1].split(",")]

class VirtualRecovery:
    def __init__(self):
        self.attempt = 0
        self.clock = 0
        self.runs = 0
        self.committed_tools = ["already-executed"]
        self.payload = ("provider-A", "original-messages", "original-system", "original-tools")

    def fail(self, cancel_at=None):
        if self.attempt >= len(DELAYS):
            return False
        delay = DELAYS[self.attempt]
        self.attempt += 1
        for _ in range(delay):
            if cancel_at is not None and self.clock >= cancel_at:
                return False
            self.clock += 1
        if cancel_at is not None and self.clock >= cancel_at:
            return False
        self.runs += 1
        return True

    def valid_response(self):
        self.attempt = 0

class TransportRetryContract(unittest.TestCase):
    def test_network_and_outer_errors_share_seven_countdowns(self):
        self.assertEqual(DELAYS, [5, 5, 10, 5, 10, 20, 10])
        body = FALLBACK.split("func waitForChatRecovery(",1)[1].split("private func recoveryTarget",1)[0]
        self.assertIn("cause == .network", body)
        self.assertIn("SessionConnectionHealth.shared.disconnected", body)
        self.assertNotIn("SessionConnectionHealth.shared.recover", body)
        self.assertIn("guard helperConfig == nil, try await waitForChatRecovery(owner", LOOP)
        self.assertIn("episode.budget.reserve(cause", body)
        self.assertIn("for remaining in stride(from: wait.seconds, through: 1, by: -1)", body)

    def test_virtual_clock_caps_mixed_failures_at_65_seconds(self):
        b = VirtualRecovery()
        for kind in ("network-1005", "429", "network-1005", "outer"):
            self.assertTrue(b.fail())
        for _ in range(3):
            self.assertTrue(b.fail())
        self.assertFalse(b.fail())
        self.assertEqual(b.clock, 65)
        self.assertEqual(b.attempt, 7)

    def test_countdown_stop_is_cancellable_and_preserves_completed_work(self):
        for second in range(66):
            b = VirtualRecovery()
            for _ in DELAYS:
                if not b.fail(cancel_at=second):
                    break
            self.assertLessEqual(b.clock, second)
            self.assertEqual(b.committed_tools, ["already-executed"])
            self.assertLess(b.runs, 7)
        self.assertIn("try Task.checkCancellation()", LOOP)
        self.assertIn("!userDidCancel", LOOP)
        final_wait = FALLBACK.split("try await Task.sleep(nanoseconds: 1_000_000_000)",1)[1].split("return true",1)[0]
        self.assertIn("try requireRecoveryOwner(episode, row: row)",final_wait)
        self.assertIn("!Task.isCancelled && !userDidCancel && sessionId == episode.session",FALLBACK)
        self.assertIn("receivedOutputRunID == episode.run && chatRecovery === episode",FALLBACK)
        self.assertIn("Self.clearUncommittedStreamTail(row, committedBlockCount: self.committedBlockCount)", LOOP)
        self.assertIn("episode.completedTools.insert(Self.pairingKey(id))", LOOP)

    def test_only_complete_valid_response_resets_shared_budget(self):
        b = VirtualRecovery()
        self.assertTrue(b.fail())
        b.valid_response()
        self.assertEqual(b.attempt, 0)
        self.assertIn("budget = ChatRecoveryBudget()", FALLBACK.split('func succeeded()',1)[1])
        success = LOOP.split('let result = try await processStreamEvents(',1)[1].split('episode.succeeded()',1)[0]
        self.assertIn('!result.isStreamInterrupted',success)
        for required in ("result.stopReason != nil", "result.stopReason != .maxTokens", "result.stopReason != .refusal", "!result.assistantText.isEmpty || !result.toolEntries.isEmpty"):
            self.assertIn(required, success)
        self.assertEqual(FALLBACK.count("episode.budget.reserve("),1)

    def test_transport_classification_excludes_security_and_auth_responses(self):
        matcher = HEALTH.split("static func matches(_ error: Error)", 1)[1].split("\n    }", 1)[0]
        self.assertIn(".networkConnectionLost", matcher)
        self.assertIn(".notConnectedToInternet", matcher)
        for forbidden in (".secureConnectionFailed", ".serverCertificate", "unauthorized", "401", "permissionDenied"):
            self.assertNotIn(forbidden, matcher)
        # HTTP auth/permission failures remain provider errors, not URLError transport codes.
        typed = (ROOT / 'src/ios/Providers/LLMError.swift').read_text()
        self.assertIn('if error is ChatConnectionLost { return .network }', typed)
        self.assertIn('NSURLErrorSecureConnectionFailed', typed)
        self.assertIn('if code == 401 { return .credential }', typed)

    def test_original_error_and_request_payload_are_not_replaced(self):
        self.assertIn("(error as? LocalizedError)?.errorDescription ?? String(describing: error)", LOOP)
        self.assertIn("throw error", LOOP)
        self.assertIn("request.provider.streamAgentMessage(", FALLBACK)
        self.assertIn("messages: request.messages", FALLBACK)
        self.assertIn("systemPrompt: request.systemPrompt", FALLBACK)
        self.assertIn("tools: request.tools", FALLBACK)
        self.assertIn("maxTokens: request.maxTokens", FALLBACK)

    def test_health_observer_and_route_are_advisory(self):
        self.assertIn("SessionConnectionHealth.shared.disconnected", FALLBACK)
        self.assertNotIn("SessionConnectionHealth.shared.recover", LOOP+FALLBACK)
        self.assertIn("NWPath is advisory", HEALTH)
        self.assertIn("cancel that stream", HEALTH)
        recover = HEALTH.split("func recover(", 1)[1].split("\n    }", 1)[0]
        self.assertNotIn("Task.sleep", recover)
        self.assertNotIn(".send(", recover)

    def test_retry_source_swift_syntax(self):
        from tree_sitter import Language, Parser
        import tree_sitter_swift
        parser = Parser(Language(tree_sitter_swift.language()))
        for path in (CHAT / "AIChatViewModel+AgentLoop.swift", CHAT / "AIChatViewModel+Fallback.swift"):
            root = parser.parse(path.read_bytes()).root_node
            pending, errors = [root], []
            while pending:
                node = pending.pop()
                if node.type == "ERROR" or node.is_missing:
                    errors.append((node.start_point, node.text[:100]))
                pending.extend(node.children)
            self.assertEqual(errors, [], str(path))

if __name__ == "__main__":
    unittest.main(verbosity=2)
