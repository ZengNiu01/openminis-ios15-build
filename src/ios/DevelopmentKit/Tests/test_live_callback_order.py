"""Regression: the parent's in-flight block must stream BELOW a job report."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

AGENT = Path(__file__).resolve().parents[2] / 'Agent'
COORD = AGENT / 'MessageList/CollectionViewMessageListV3/Coordinator'
MISC = (AGENT / 'Chat/AIChatViewModel+Misc.swift').read_text()
SNAP = (COORD / 'MessageListV3Coordinator+Snapshot.swift').read_text()
FOLD = (COORD / 'MessageListV3Coordinator+ToolFolding.swift').read_text()


class LiveReportTests(unittest.TestCase):
    def test_only_deferred_job_reports_anchor(self):
        gate = MISC.index('if deferUntilIdle, let report = chatMsg.agentCallback, report.kind != .scheduled')
        capture = MISC.index('chatMsg.liveCallbackAnchor =')
        self.assertLess(gate, capture)
        self.assertLess(capture, MISC.index('promptQueue.append(prompt)'))

    def test_capture_only_stable_prefix_of_running_row(self):
        self.assertIn('let runningID = toolFoldRunningMessageId', MISC)
        self.assertIn('if parent.id == runningID', MISC)
        self.assertIn('min(edge, max(0, committedBlockCount))', MISC)
        self.assertIn('parent.blocks.prefix(edge).last?.id', MISC)
        for state in ('running', 'streaming'):
            self.assertIn(f'if case .{state} = status {{ edge -= 1; continue }}', MISC)

    def test_tail_before_footer_and_interior_before_fold(self):
        interior = SNAP.index('if let cards = reports?[bi]')
        fold = SNAP.index('newItems.append(.toolGroup(', interior)
        tail = SNAP.index('if let cards = reports?[blocks.count]')
        footer = SNAP.index('newItems.append(.assistantFooter(message.id))', interior)
        self.assertLess(interior, fold)
        self.assertLess(fold, tail)
        self.assertLess(tail, footer)
        self.assertIn('run.memberIds.dropLast().contains(where: reportEdges.contains)', FOLD)
        self.assertIn('if inlineReports.moved.contains(message.id) { continue }', SNAP)

    def test_only_chain_cards_from_the_same_parent(self):
        resolver = SNAP.split('private func liveReportRows(', 1)[1].split('func applySnapshot(', 1)[0]
        self.assertIn('let previous = messages[index - 1]', resolver)
        self.assertIn('guard moved.contains(previous.id), previous.liveCallbackAnchor?.message == parent.id else { continue }', ' '.join(resolver.split()))

    def test_stream_resumes_after_inline_cards(self):
        self.assertIn('inlineReports.moved.contains(card) else { break }', SNAP)
        self.assertEqual(SNAP.count('if segment < end { ranges.append(segment..<end) }'), 2)

    def test_swift_capture_and_replay(self):
        # Execute the production anchor, row resolver and range scan on lightweight rows.
        frontend = os.environ.get('SWIFT_FRONTEND')
        swift = [frontend, '-interpret'] if frontend else [shutil.which('swift')]
        if not swift[0]:
            self.skipTest('requires Swift or SWIFT_FRONTEND')
        capture = MISC[MISC.index('let runningID = toolFoldRunningMessageId'):
                       MISC.index('\n        }\n        if usingComposer && !silent')]
        resolve = SNAP[SNAP.index('private func liveReportRows('):SNAP.index('func applySnapshot(')]
        scan = SNAP[SNAP.index('for id in streamingIds {'):SNAP.index('// [T-ios-compacting-row-vanishes-on-scroll]')]
        program = '''import Foundation
enum Role { case assistant, user }
enum Status { case running, streaming(bytes: Int), success }
final class Block {
    let id = UUID(); var text = ""; var toolStatus: Status?
}
final class ChatMessage {
    let id = UUID(); var role = Role.user; var blocks = [Block]()
    var isCompactedHistory = false
    var liveCallbackAnchor: (message: UUID, after: UUID?)?
}
enum Row: Equatable { case assistantHeader(UUID), body(UUID), wholeMessage(UUID) }
struct Replay {
    var messageIndex: [UUID: Int] = [:]
    static func item(_ row: Row, belongsTo id: UUID) -> Bool { row == .body(id) }
    func capture(_ parent: ChatMessage, _ committedBlockCount: Int) -> ChatMessage {
        let messages = [parent], chatMsg = ChatMessage()
        let toolFoldRunningMessageId: UUID? = parent.id
''' + capture + '''
        return chatMsg
    }
''' + resolve + '''
    mutating func verify() {
        let parent = ChatMessage(), prior = Block(), live = Block()
        parent.role = .assistant; parent.blocks = [prior, live]; messageIndex[parent.id] = 0
        live.text = "first"; let a = capture(parent, 1)
        live.text += " later"; let b = capture(parent, 1)
        let messages = [parent, a, b]
        let inlineReports = liveReportRows(messages, excluding: nil)
        precondition(inlineReports.rows[parent.id]?[1] == [a.id, b.id])
        parent.blocks = [prior, Block()] // retry removes and replaces the same slot
        precondition(liveReportRows(messages, excluding: nil).rows[parent.id]?[1] == [a.id, b.id])
        parent.blocks[1].toolStatus = .running
        precondition(capture(parent, 2).liveCallbackAnchor?.after == prior.id)
        parent.blocks[1].toolStatus = .success
        precondition(capture(parent, 2).liveCallbackAnchor?.after == parent.blocks[1].id)
        let streamingIds = [parent.id]
        var ranges: [Range<Int>] = []
        let newItems: [Row] = [.assistantHeader(parent.id), .body(parent.id), .wholeMessage(a.id),
                               .wholeMessage(b.id), .body(parent.id), .body(parent.id), .wholeMessage(UUID())]
''' + scan + '''
        precondition(ranges == [0..<2, 4..<6])
        precondition(liveReportRows([parent, ChatMessage(), a], excluding: nil).moved.isEmpty)
        let other = ChatMessage(); other.role = .assistant; messageIndex[other.id] = 2
        let otherCard = capture(other, 0)
        let mixed = liveReportRows([parent, ChatMessage(), other, otherCard, a], excluding: nil)
        precondition(mixed.moved == Set([otherCard.id]))
        precondition(mixed.rows[parent.id] == nil)
        parent.blocks = []
        precondition(liveReportRows(messages, excluding: nil).moved.isEmpty)
        let empty = capture(parent, 0)
        precondition(liveReportRows([parent, empty], excluding: nil).rows[parent.id]?[0] == [empty.id])
    }
}
var replay = Replay(); replay.verify()
'''
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'Replay.swift'
            path.write_text(program)
            subprocess.run([*swift, str(path)], check=True, timeout=45)


if __name__ == '__main__':
    unittest.main()
