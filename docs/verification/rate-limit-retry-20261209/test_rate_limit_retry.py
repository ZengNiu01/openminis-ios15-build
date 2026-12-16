#!/usr/bin/env python3
"""Python behavioral model + production Swift source checks, NOT Swift execution.
Run: python3 docs/verification/rate-limit-retry-20261209/test_rate_limit_retry.py -v
"""
from pathlib import Path
from itertools import product
import asyncio
import re
import unittest

ROOT = Path(__file__).resolve().parents[3]
FALLBACK = ROOT / 'src/ios/Agent/Chat/AIChatViewModel+Fallback.swift'
LOOP = ROOT / 'src/ios/Agent/Chat/AIChatViewModel+AgentLoop.swift'
ERROR = ROOT / 'src/ios/Providers/LLMError.swift'
FB, AL, ERR = (p.read_text() for p in (FALLBACK, LOOP, ERROR))
DELAYS = [int(x) for x in re.search(r'static let delays = \[([^]]+)\]', FB)[1].split(',')]
MAX = len(DELAYS)



class RateLimit(Exception): pass
class Rejected(Exception): pass
class Removed(Exception): pass


class State:
    def __init__(self):
        self.attempts, self.errors, self.requests = {}, {}, {}

    def reserve(self, key):
        n = self.attempts.get(key, 0)
        if n >= MAX:
            raise RateLimit()
        self.attempts[key] = n + 1
        return n + 1

    def success(self, key):
        self.attempts.pop(key, None)
        self.errors.pop(key, None)


class Runner:
    """Logical request, including lazy stream consumption and nested routing.
    The virtual clock only advances during countdown; no wall-clock network wait.
    """
    def __init__(self, state=None):
        self.state = state or State()
        self.time = 0
        self.sent, self.countdowns = [], []
        self.cancel_at = None
        self.available = True
        self.message_exists = True
        self.build_runs = 1  # committed work BEFORE model retry, never replayed
        self.history = (('tool_use', 'build-42'), ('tool_result', 'build-42', 'ok'))
        self.committed = [('text', 'earlier'), ('tool', 'done', 'build-42')]
        self.blocks = list(self.committed)
        self.error = None
        self.attempt = self.countdown = 0

    def cancel_check(self):
        if self.cancel_at is not None and self.time >= self.cancel_at:
            raise asyncio.CancelledError()

    async def wait(self, key):
        self.cancel_check()
        self.attempt = self.state.reserve(key)
        delay = DELAYS[self.attempt - 1]
        self.countdowns.append((key, self.attempt, delay))
        self.error = '模型限流'
        try:
            for remaining in range(delay, 0, -1):
                self.countdown = remaining
                self.time += 1
                self.cancel_check()
        finally:
            self.attempt = self.countdown = 0
            self.error = None

    async def request(self, key, outcomes, payload=None):
        payload = payload or (self.history, 'system', ('build',), 1000, 'high')
        if key not in self.state.errors or key not in self.state.requests:
            self.state.requests[key] = payload
        payload = self.state.requests[key]
        while True:
            self.cancel_check()
            if key in self.state.errors:
                await self.wait(key)
            self.cancel_check()
            if not self.available:
                raise Removed()
            if not self.message_exists:
                raise asyncio.CancelledError()
            self.sent.append((key, self.time, payload))
            outcome = next(outcomes)
            if outcome == 'reject':
                raise Rejected()
            # Handshake error, lazy-stream error before tokens, and error AFTER
            # text/tool metadata all share the SAME budget.
            if outcome in ('handshake429', 'lazy429', 'partial429'):
                if outcome == 'partial429':
                    self.blocks.extend([('text', 'partial'), ('tool', 'streaming', 'new')])
                self.state.errors[key] = RateLimit()
                self.blocks = list(self.committed)
                continue
            if outcome == 'empty':
                return outcome  # no reset: wrapper/metadata is not usable success
            self.state.success(key)
            return outcome

    async def group(self, entries, strategy='limited'):
        # Both strategies enter the throttle handler before fallback.
        last = None
        for key, outcomes in entries:
            try:
                return await self.request(key, iter(outcomes))
            except (RateLimit, Rejected) as error:
                last = error
        raise last


class BehavioralTests(unittest.IsolatedAsyncioTestCase):
    async def test_fixed_five_seconds_initial_plus_five_all_handshakes(self):
        r = Runner()
        with self.assertRaises(RateLimit):
            await r.request('A', iter(['handshake429'] * 8))
        self.assertEqual([t for _, t, _ in r.sent], [0, 5, 10, 20, 25, 35, 55, 65])
        self.assertEqual([n for _, n, _ in r.countdowns], [1, 2, 3, 4, 5, 6, 7])
        self.assertEqual((r.attempt, r.countdown, r.error), (0, 0, None))

    async def test_all_64_handshake_lazy_mixes_never_exceed_five_retries(self):
        for failures in product(('handshake429', 'lazy429'), repeat=8):
            with self.subTest(failures=failures):
                r = Runner()
                with self.assertRaises(RateLimit):
                    await r.request('A', iter(failures))
                self.assertEqual(len(r.sent), 8)
                self.assertEqual(r.time, 65)
                # Outer fallback/autoRetry re-entry is allowed, but MUST NOT send.
                with self.assertRaises(RateLimit):
                    await r.request('A', iter(['success']))
                self.assertEqual(len(r.sent), 8)

    async def test_partial_output_does_not_reset_or_replay_committed_work(self):
        r = Runner()
        with self.assertRaises(RateLimit):
            await r.request('A', iter(['partial429'] * 8))
        self.assertEqual(len(r.sent), 8)
        self.assertEqual(r.blocks, r.committed)
        self.assertEqual(r.build_runs, 1)
        self.assertTrue(all(payload[0] == r.history for _, _, payload in r.sent))
        self.assertEqual(len({repr(p) for _, _, p in r.sent}), 1)

    async def test_usable_response_resets_then_next_limit_starts_at_one(self):
        r = Runner()
        await r.request('A', iter(['handshake429'] * 4 + ['success']))
        self.assertNotIn('A', r.state.attempts)
        await r.request('A', iter(['lazy429'] * 5 + ['success']))
        self.assertEqual([n for _, n, _ in r.countdowns], [1, 2, 3, 4, 1, 2, 3, 4, 5])

    async def test_lazy_empty_wrapper_cannot_reset_budget(self):
        r = Runner()
        await r.request('A', iter(['handshake429', 'empty']))
        self.assertEqual(r.state.attempts['A'], 1)
        with self.assertRaises(RateLimit):
            await r.request('A', iter(['lazy429'] * 7))
        self.assertEqual(len(r.sent), 8)

    async def test_both_group_strategies_wait_full_budget_then_use_next(self):
        for strategy in ('always', 'limited'):
            r = Runner()
            result = await r.group([('A', ['lazy429'] * 8), ('B', ['success'])], strategy)
            self.assertEqual(result, 'success')
            self.assertEqual([key for key, _, _ in r.sent], ['A'] * 8 + ['B'])
            self.assertEqual(r.sent[-1][1], 65)

    async def test_all_group_members_exhaust_without_cycling_extra_sends(self):
        r = Runner()
        with self.assertRaises(RateLimit):
            await r.group([('A', ['lazy429'] * 8), ('B', ['handshake429'] * 8)])
        self.assertEqual(len(r.sent), 16)
        self.assertEqual(r.time, 130)

    async def test_cancel_each_countdown_tick_and_boundary_no_late_request(self):
        for cancel_at in range(6):
            r = Runner()
            r.cancel_at = cancel_at
            with self.assertRaises(asyncio.CancelledError):
                await r.request('A', iter(['handshake429', 'success']))
            self.assertEqual(len(r.sent), 0 if cancel_at == 0 else 1)
            self.assertEqual((r.attempt, r.countdown, r.error), (0, 0, None))

    async def test_provider_removed_or_message_gone_before_resend(self):
        for field, error in [('available', Removed), ('message_exists', asyncio.CancelledError)]:
            r = Runner()
            # Existing failed request, removal/deletion occurs during countdown.
            r.state.errors['A'] = RateLimit()
            setattr(r, field, False)
            with self.assertRaises(error):
                await r.request('A', iter(['success']))
            self.assertEqual(r.sent, [])

    async def test_request_session_and_entry_isolation_and_manual_retry(self):
        a, b = Runner(), Runner()
        with self.assertRaises(RateLimit):
            await a.request('same-model-entry', iter(['handshake429'] * 8))
        await b.request('same-model-entry', iter(['lazy429', 'success']))
        self.assertEqual(b.countdowns[0][1], 1)
        await a.request('other-provider-same-model', iter(['lazy429', 'success']))
        self.assertEqual(a.countdowns[-1][1], 1)
        # Manual retry starts a new logical run/request with fresh state.
        manual = Runner()
        await manual.request('same-model-entry', iter(['handshake429', 'success']))
        self.assertEqual(manual.countdowns[0][1], 1)

    async def test_invalid_request_and_key_keep_immediate_fallback(self):
        r = Runner()
        await r.group([('bad-400-or-401', ['reject']), ('B', ['success'])])
        self.assertEqual(r.time, 0)
        self.assertEqual(r.countdowns, [])


def swift_body(source, marker):
    """Function spans found by matching braces; assertions inspect source only."""
    start = source.index(marker)
    brace = source.index('{', start)
    depth = 0
    for i in range(brace, len(source)):
        if source[i] == '{': depth += 1
        if source[i] == '}':
            depth -= 1
            if depth == 0: return source[brace:i + 1]
    raise AssertionError(marker)


class ProductionSourceTests(unittest.TestCase):
    def test_budget_is_local_and_shared_across_every_dispatch(self):
        self.assertEqual(DELAYS, [5, 5, 10, 5, 10, 20, 10])
        self.assertEqual(AL.count('let rateLimitState = ChatRateLimitRetryState()'), 1)
        # Every group/ladder call in the agent iteration receives the shared object.
        for source in (AL, FB):
            for match in re.finditer(r'(?:=|await) (?:try await )?streamWith(?:AutoRetry|GroupFallback(?:UntilContent)?)\(', source):
                depth = 1
                end = match.end()
                while depth:
                    if source[end] == '(': depth += 1
                    if source[end] == ')': depth -= 1
                    end += 1
                call = source[match.start():end]
                self.assertIn('rateLimitState: rateLimitState', call)
        self.assertNotIn('static var attempts', FB[:FB.index('// END ChatRateLimitRetryState')])

    def test_no_lazy_success_and_consumption_uses_new_parser(self):
        send = swift_body(FB, 'func streamWithRateLimitRetry(')
        consume = swift_body(FB, 'func processStreamWithRateLimitRetry(')
        self.assertNotIn('responseSucceeded', send)
        self.assertIn('state.didOpen(request)', send)
        self.assertIn('let result = try await processStreamEvents', consume)
        self.assertIn('!result.isStreamInterrupted', consume)
        self.assertIn('!result.assistantText.isEmpty || !result.toolEntries.isEmpty', consume)
        self.assertLess(consume.index('let result = try await'), consume.index('state.responseSucceeded'))
        self.assertNotIn('processStreamEvents(', AL)

    def test_model_identity_original_payload_and_availability_are_kept(self):
        send = swift_body(FB, 'func streamWithRateLimitRetry(')
        consume = swift_body(FB, 'func processStreamWithRateLimitRetry(')
        for required in ('request.provider.streamAgentMessage', 'messages: request.messages',
                         'systemPrompt: request.systemPrompt', 'tools: request.tools',
                         'maxTokens: request.maxTokens', 'thinkingLevel: request.thinkingLevel',
                         'providerProblem(forEntryId: entryId)', 'self.messages.contains(where:'):
            self.assertIn(required, send)
        self.assertIn('let responseProvider = opened?.provider ?? provider', consume)
        self.assertIn('state.failure(for: key) == nil ? nil : state.request(for: key)', send)
        self.assertIn('if let entry = resolveCurrentEntry()', FB)  # existing user-switch path
        self.assertGreaterEqual(FB.count('pendingModelSwitch'), 3)

    def test_stream_cleanup_by_stable_id_only_uncommitted_no_tool_execution(self):
        consume = swift_body(FB, 'func processStreamWithRateLimitRetry(')
        self.assertIn('messages.firstIndex(where: { $0.id == messageId })', consume)
        self.assertIn('Self.clearUncommittedStreamTail(messages[index], committedBlockCount: committedBlockCount)', consume)
        for forbidden in ('agentHistory.append', 'executeTool(', 'runTools(', 'build(', 'install('):
            self.assertNotIn(forbidden, consume)
        cleanup = swift_body(AL, 'static func clearUncommittedStreamTail(')
        self.assertIn('Array(message.blocks[0..<lowerBound])', cleanup)

    def test_cancel_before_wait_and_send_and_ui_always_cleaned(self):
        wait = swift_body(FB, 'private func waitForRateLimitRetry(')
        send = swift_body(FB, 'func streamWithRateLimitRetry(')
        self.assertIn('defer {', wait)
        self.assertIn('autoRetryAttempt = 0', wait)
        self.assertIn('autoRetryCountdown = 0', wait)
        self.assertIn('chatMessage?.error = nil', wait)
        self.assertLess(wait.index('Task.checkCancellation()'), wait.index('state.reserveRetry'))
        self.assertIn('try await Task.sleep(nanoseconds: 1_000_000_000)', wait)
        self.assertGreaterEqual(send.count('Task.checkCancellation()'), 2)
        self.assertLess(send.rindex('Task.checkCancellation()'), send.index('request.provider.streamAgentMessage'))

    def test_rate_limit_exhaustion_does_not_enter_network_ladder_or_always_bypass(self):
        auto = swift_body(FB, 'func streamWithAutoRetry(')
        group = swift_body(FB, 'func streamWithGroupFallback(')
        self.assertIn('error.isRetryable && !error.isRateLimitForChatRetry', auto)
        self.assertLess(group.index('streamWithRateLimitRetry('), group.index('groupFallbackStrategy == .always'))
        self.assertIn('error.isFallbackable || error.isRateLimitForChatRetry', group)
        until = swift_body(FB, 'func streamWithGroupFallbackUntilContent(')
        self.assertIn('catch let error as LLMError where error.isRateLimitForChatRetry', until)
        self.assertIn('rateLimitState: rateLimitState', until)

    def test_strict_codes_not_general_quota_or_permanent_error_retry(self):
        classify = swift_body(ERR, 'var isRateLimitForChatRetry: Bool')
        patterns = re.findall(r'#"(.*?)"#', classify)
        self.assertEqual(len(patterns), 2)
        exclude, include = (re.compile(p, re.I) for p in patterns)
        def accepted(message):
            return not exclude.search(message) and bool(include.search(message))
        for message in ('[rate_limit_exceeded] request too fast',
                        '{"type":"rate_limit_error"}', 'RATE_LIMIT_EXCEEDED'):
            self.assertTrue(accepted(message), message)
        for message in ('HTTP 400 bad request', 'HTTP 401 unauthorized', 'HTTP 429',
                        'quota exhausted', 'insufficient_quota', 'rate_limit_exceeded insufficient_quota',
                        'billing_hard_limit_reached rate_limit_error', 'not_rate_limit_exceeded',
                        'ToolCountCompaction failed', 'maximum context length exceeded'):
            self.assertFalse(accepted(message), message)
        retryable = swift_body(ERR, 'var isRetryable: Bool')
        self.assertIn('case .networkError, .transientError:', retryable)
        self.assertIn('.rateLimited, .cancelled, .unknown:', retryable)

    def test_production_swift_tree_sitter_syntax_only(self):
        # Tree-sitter is a parser, NOT swiftc type checking or an Xcode build.
        try:
            from tree_sitter import Language, Parser
            import tree_sitter_swift
        except ImportError:
            self.skipTest('tree-sitter-swift unavailable; no Swift compilation claimed')
        parser = Parser(Language(tree_sitter_swift.language()))
        for path in (FALLBACK, LOOP, ERROR):
            tree = parser.parse(path.read_bytes())
            errors = []
            def visit(node):
                if node.type == 'ERROR' or node.is_missing:
                    errors.append((node.type, node.start_point, node.end_point))
                for child in node.children: visit(child)
            visit(tree.root_node)
            self.assertEqual(errors, [], f'{path.name}: {errors[:8]}')


if __name__ == '__main__':
    unittest.main()
