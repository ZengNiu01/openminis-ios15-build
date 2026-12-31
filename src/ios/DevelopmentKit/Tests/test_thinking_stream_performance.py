"""Regression checks for streaming thinking. SWIFT_FRONTEND may name swift-frontend."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

IOS = Path(__file__).resolve().parents[2]
MODEL = (IOS / 'Agent/Chat/ChatModels.swift').read_text()
SSE = (IOS / 'Agent/Chat/AIChatViewModel+SSEStream.swift').read_text()
VIEW = (IOS / 'Views/Chat/AssistantBlockView.swift').read_text()
VM = (IOS / 'Agent/Chat/AIChatViewModel.swift').read_text()
RESUME = (IOS / 'Agent/Chat/AIChatViewModel+StreamingUI.swift').read_text()

SWIFT_STUBS = '''import Foundation
protocol ObservableObject {}
var writes = 0
@propertyWrapper struct Published<T> {
    var wrappedValue: T { didSet { writes += 1 } }
}
'''


def swift_fixture():
    # Compile the production window, clock, cache and flush code, replacing
    # only the Combine publisher and the unrelated properties of a chat block.
    model = MODEL[MODEL.index('struct ThinkingWindow:'):MODEL.index('    /// Status for tool blocks')]
    return SWIFT_STUBS + '''enum AssistantBlockKind { case thinking, text }
''' + model + '''
    init(_ text: String = "") { self.kind = .thinking; self.content = text }
}
''' + r'''
let zero = Date(timeIntervalSinceReferenceDate: 0)
let a = AssistantBlock()
let b = AssistantBlock("历史")
precondition(a.receiveThinkingFrame(ThinkingFrame("a"), suspended: true, at: zero))
precondition(a.receiveThinkingFrame(ThinkingFrame("ab"), suspended: true, at: zero + 0.5))
precondition(a.content.isEmpty && b.content == "历史")
a.flushThinkingBuffer()
precondition(a.content == "ab" && writes == 1)
a.flushThinkingBuffer()
a.receiveThinkingFrame(ThinkingFrame("ab"), suspended: false, at: zero + 0.6)
precondition(writes == 1)
a.receiveThinkingFrame(ThinkingFrame("ab\u{301}"), suspended: false, at: zero + 0.7)
precondition(a.thinkingCharacterCount == 2 && writes == 2 && a.content.utf8.count == 4)
precondition(a.receiveThinkingFrame(ThinkingFrame("ab\u{301}c"), suspended: true, at: zero + 1))
precondition(!a.receiveThinkingFrame(ThinkingFrame("ab\u{301}cd"), suspended: true, at: zero + 4))
precondition(a.content == "ab\u{301}cd")
precondition(a.receiveThinkingFrame(ThinkingFrame("ab\u{301}cde"), suspended: true, at: zero + 4.5))
a.receiveThinkingFrame(ThinkingFrame("ab\u{301}cdef"), suspended: false, at: zero + 4.6)
a.flushThinkingBuffer()
precondition(a.content == "ab\u{301}cdef")
precondition(b.thinkingWindow(streaming: false).text == "历史" && b.thinkingCharacterCount == 2)
b.content = "新消息"
precondition(b.thinkingWindow(streaming: false).text == "新消息" && b.thinkingCharacterCount == 3)
let old = ThinkingFrame("👩").window
let joined = ThinkingFrame("👩\u{200d}💻").window
precondition(old.text + joined.suffixToAppend(after: old)! == joined.text)
precondition(joined.shown == 1 && joined.total == 1)
let longLine = String(repeating: "思", count: 15000) + "\n"
let ending = ThinkingFrame(longLine).window
precondition(ending.shown > 1600 && ending.text.hasSuffix("思\n"))
let archived = AssistantBlock(longLine)
precondition(archived.thinkingWindow(streaming: true).shown <= 2000)
precondition(archived.thinkingWindow(streaming: false).shown == 8000)
precondition(archived.content == longLine)
for (length, tier) in [(1499,0.25),(1500,0.45),(3999,0.45),(4000,0.70)] {
    precondition(AssistantBlock.thinkingFlushInterval(forLength: length) == tier)
}
var clock = ThinkingFrameClock()
var full = ""
var last: ThinkingWindow?
var frames = 0, appends = 0
let parts = ["思", "考", "e", "\u{301}", "👩", "\u{200d}", "💻", "。", "\n", "x"]
for i in 0..<12000 {
    full += parts[i % parts.count]
    guard let frame = clock.frame(for: full, at: zero + Double(i) / 100) else { continue }
    frames += 1
    let w = frame.window
    precondition(frame.text == full && w.total == full.count && w.shown == w.text.count)
    precondition(w.shown <= 2000 && full.hasSuffix(w.text))
    if let previous = last, let tail = w.suffixToAppend(after: previous) {
        appends += 1
        precondition((previous.text + tail).utf8.elementsEqual(w.text.utf8))
    }
    last = w
}
precondition(frames > 150 && frames <= 480 && appends > frames / 2)
let final = AssistantBlock()
final.receiveThinkingFrame(ThinkingFrame(full), suspended: false, at: zero + 120)
precondition(final.content.utf8.elementsEqual(full.utf8))
print("12000 deltas at 100/s, \(frames) frames, \(appends) appendable, \(full.count) chars, last frame intact")
'''


def output_fixture():
    # Keep the production ledger, omitting only the UI snapshot entry points.
    metrics = (IOS / 'DevelopmentKit/ChatRunStatusMetrics.swift').read_text()
    metrics = (metrics[:metrics.index('    @MainActor static func snapshot(')] +
               metrics[metrics.index('    mutating func begin('):metrics.index('@MainActor extension AIChatViewModel')])
    meter = VM[VM.index('final class ReceivedOutputMeter:'):VM.index('// MARK: - View Model')]
    fields = VM[VM.index('    var chatRunMetrics ='):VM.index('    var taskAttentionRunID')]
    accounting = VM[VM.index('    var receivedOutputRunID:'):VM.index('    @Published var isProcessing')]
    return SWIFT_STUBS + meter + metrics + '''
enum FileToolIO { struct LineChanges { let addedLines, removedLines: Int } }
final class AssistantBlock {
    enum Kind { case fileWriteTool, fileEditTool, shellTool, delegateTool, memoryTool, other }
    enum Status { case streaming, running, success, failed, cancelled }
    let id = UUID(), kind = Kind.other
    var toolUseId: String?
    var previewSourceRowID: String?
    var toolStatus: Status? = .running
}
final class Model {
    enum Role { case assistant }
    let history = AssistantBlock(), tool = AssistantBlock()
    var messages: [(role: Role, blocks: [AssistantBlock])] { [(.assistant, [history])] }
    var reads = 0
    var toolPreviewBlocks: [AssistantBlock] { reads += 1; return [history, tool] }
''' + fields + accounting + '''
}
let vm = Model(), t = Date(timeIntervalSinceReferenceDate: 0)
vm.beginReceivedOutputRun()
let run = vm.receivedOutputRunID, first = UUID(), retry = UUID(), next = UUID()
vm.chatRunMetrics.startStream(run: run, stream: first, at: t)
writes = 0
for n in [20, 20, 8] { vm.recordReceivedOutput(run: run, stream: first, estimate: n) }
precondition(vm.receivedOutputTokens == 20 && writes == 1 && vm.reads == 0)

// Interrupted stream: its time counts, but the retry replaces its estimate.
vm.chatRunMetrics.endStream(run: run, stream: first, at: t + 1)
vm.beginReceivedOutputRun()
vm.chatRunMetrics.startStream(run: run, stream: retry, at: t + 3)
vm.recordReceivedOutput(run: run, stream: retry, estimate: 15, reported: 12, ended: true)
vm.recordReceivedOutput(run: run, stream: retry, estimate: 99, reported: 99, ended: true)
vm.chatRunMetrics.endStream(run: run, stream: retry, at: t + 4)
precondition(vm.chatRunMetrics.output(now: t + 4) == (20, 10, true))
precondition(writes == 1 && vm.reads == 1)

vm.chatRunMetrics.startStream(run: run, stream: next, at: t + 5)
vm.recordReceivedOutput(run: run, stream: next, estimate: 9, reported: 12, ended: true)
precondition(vm.receivedOutputTokens == 24 && !vm.receivedOutputEstimated && writes == 3)
vm.tool.toolStatus = .success
let pending = AssistantBlock()
let tools = vm.chatRunMetrics.tools(visible: [], all: [vm.history, vm.tool, pending, pending])
precondition(vm.chatRunMetrics.toolCounts(for: tools) == (1, 2))
vm.chatRunMetrics.finish(at: t + 7, tools: [pending])
vm.receivedOutputRunActive = false
pending.toolStatus = .success
precondition(vm.chatRunMetrics.toolCounts(for: tools) == (1, 2))
precondition(vm.chatRunMetrics.output(now: t + 100) == (24, 6, false))

vm.beginReceivedOutputRun()
vm.recordReceivedOutput(run: run, stream: UUID(), estimate: 99, ended: true)
precondition(vm.receivedOutputRunID != run && vm.receivedOutputTokens == 0 && vm.receivedOutputEstimated)
precondition(vm.chatRunMetrics.output(now: t + 100).tokens == nil)
vm.recordReceivedOutput(run: vm.receivedOutputRunID, stream: retry, estimate: 3, ended: true)
precondition(vm.chatRunMetrics.output(now: t + 100) == (3, nil, true))
'''


class ThinkingPerformanceTests(unittest.TestCase):
    def run_swift(self, fixture):
        frontend = os.environ.get('SWIFT_FRONTEND')
        cmd = [frontend, '-interpret'] if frontend else [shutil.which('swift')]
        if not cmd[0]:
            self.skipTest('install Swift or specify SWIFT_FRONTEND')
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp).resolve() / f'{fixture.__name__}.swift'
            path.write_text(fixture())
            subprocess.run([*cmd, str(path)], check=True, timeout=120)

    def test_swift_window_cache_unicode_and_pacing(self):
        self.run_swift(swift_fixture)

    def test_swift_output_retry_correction_and_frozen_metrics(self):
        self.run_swift(output_fixture)

    def test_only_token_badge_observes_meter(self):
        area = (IOS / 'Views/Chat/AIChatView/AIChatView+MessagesArea.swift').read_text()
        parent, badge = area.split('private struct MinisReceivedTokensView:', 1)
        self.assertIn('MinisReceivedTokensView(vm: vm.outputMeter, running: vm.isProcessing)', parent)
        self.assertIn('@ObservedObject var vm: ReceivedOutputMeter', badge.split('\n}', 1)[0])
        self.assertNotIn('ReceivedOutputMeter', parent)
        model = VM.split('final class AIChatViewModel:', 1)[1]
        self.assertIn('let outputMeter = ReceivedOutputMeter()', model)
        self.assertNotRegex(model, r'@Published\s+var (?:receivedOutput|chatRunMetrics|outputMeter)')
        self.assertNotIn('outputMeter.objectWillChange', model)

    def test_throttled_delta_stays_off_main(self):
        live = SSE.split('case .thinkingDelta(let text):', 1)[1].split('case .reasoningContent(', 1)[0]
        hot = live.split('result.thinkingText += text', 1)[1]
        self.assertNotIn('MainActor.run', hot)
        self.assertNotIn('thinkingText.count', hot)
        self.assertIn('if let frame = thinkingClock.frame(', hot)
        self.assertEqual(hot.count('await self.applyThinkingFrame('), 1)
        self.assertIn('thinkingClock = ThinkingFrameClock()', live)

    def test_segment_identity_and_cleanup(self):
        self.assertIn('guard block.id == target.id, block.kind == .thinking', SSE)
        self.assertIn('streamingUIUpdatesSuspended && !final', SSE)
        self.assertEqual(SSE.count('await finishThinkingSegment()'), 5)
        self.assertIn('} catch is CancellationError {\n            await finishThinkingSegment()', SSE)
        self.assertIn('await finishThinkingSegment()\n        if let err = _streamError', SSE)
        self.assertIn('case .done(let reason):\n                await finishThinkingSegment()', SSE)
        self.assertLess(RESUME.index('block.flushThinkingBuffer()'), RESUME.index('onStreamingUIUpdatesResumed?()'))

    def test_native_tail_preserves_read_position(self):
        tail = VIEW.split('private struct LiveThinkingTail:', 1)[1].split('enum ThinkingAutoExpand', 1)[0]
        self.assertIn('view.delegate = view', tail)
        self.assertIn('guard following, !isDragging, !isDecelerating', tail)
        self.assertIn('textStorage.append(', tail)
        self.assertIn('scrollViewDidEndDecelerating', tail)
        self.assertIn('following = bottom - contentOffset.y <= 12', tail)
        self.assertNotIn('lastReportedBodyHeight > Self.bodyMaxHeight', VIEW)
        self.assertIn('LiveThinkingTail(window: window)', VIEW)
        self.assertIn('thinkingText.textSelection(.enabled)', VIEW)
        self.assertNotIn('proxy.scrollTo("thinkingBottom"', VIEW)

    def test_token_ticks_do_not_scan_tool_history(self):
        path = VM.split('func recordReceivedOutput(', 1)[1].split('@Published var isProcessing', 1)[0]
        self.assertIn('if estimated != receivedOutputEstimated', path)
        self.assertEqual(path.count('toolPreviewBlocks'), 1)
        self.assertIn('if ended { chatRunMetrics.observeTools(toolPreviewBlocks) }', path)
        self.assertEqual(SSE.count('self.chatRunMetrics.observeTools(['), 2)


if __name__ == '__main__':
    unittest.main()
