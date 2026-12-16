import XCTest
@testable import Minis

/// Add to the app's test target on a Mac. Linux validation parses this file;
/// it does not claim to execute XCTest or Apple SDK type checking.
final class ChatRunStatusMetricsTests: XCTestCase {
    let zero = Date(timeIntervalSince1970: 100)

    func testNoEvidenceIsNil() {
        let value = ChatRunStatusMetrics().output(now: zero)
        XCTAssertNil(value.tokens)
        XCTAssertNil(value.speed)
        XCTAssertNil(ChatRunStatusMetrics.fraction(used: 0, total: 0))
        XCTAssertEqual(ChatRunStatusMetrics.fraction(used: 0, total: 2), 0)
        XCTAssertEqual(ChatRunStatusMetrics.fraction(used: 3, total: 2), 1)
    }

    func testCountsOnlyActualTerminalStatuses() {
        let blocks = [AssistantBlock(kind: .text, content: "", toolStatus: .running),
                      AssistantBlock(kind: .text, content: "", toolStatus: .streaming(bytes: 4)),
                      AssistantBlock(kind: .text, content: "", toolStatus: .success),
                      AssistantBlock(kind: .text, content: "", toolStatus: .failed(message: "failure")),
                      AssistantBlock(kind: .text, content: "", toolStatus: .cancelled)]
        XCTAssertEqual(ChatRunStatusMetrics.completedCount(blocks), 3)
    }

    func testStreamIntervalsExcludeToolAndRecoveryWait() {
        var m = ChatRunStatusMetrics()
        let run = UUID(), a = UUID(), b = UUID()
        m.begin(run: run, existingTools: [])
        m.startStream(run: run, stream: a, at: zero)
        m.endStream(run: run, stream: a, at: zero.addingTimeInterval(2))
        m.startStream(run: run, stream: b, at: zero.addingTimeInterval(100))
        m.endStream(run: run, stream: b, at: zero.addingTimeInterval(102))
        m.record(run: run, tokens: 80, estimated: false)
        XCTAssertEqual(m.output(now: zero.addingTimeInterval(500)).speed, 20)
        XCTAssertFalse(m.output(now: zero).estimated)
    }

    func testStopFreezesTokensSpeedAndToolCounts() {
        var m = ChatRunStatusMetrics()
        let run = UUID(), stream = UUID()
        let tool = AssistantBlock(kind: .text, content: "", toolStatus: .running)
        m.begin(run: run, existingTools: [])
        m.startStream(run: run, stream: stream, at: zero)
        m.record(run: run, tokens: 20, estimated: true)
        m.finish(at: zero.addingTimeInterval(2), tools: [tool])
        tool.toolStatus = .success // late callback cannot rewrite a finished run
        m.record(run: run, tokens: 900, estimated: false)
        m.endStream(run: run, stream: stream, at: zero.addingTimeInterval(999))
        XCTAssertEqual(m.output(now: zero.addingTimeInterval(1000)).speed, 10)
        XCTAssertEqual(m.output(now: zero).tokens, 20)
        XCTAssertTrue(m.output(now: zero).estimated)
        XCTAssertEqual(m.toolCounts(visible: [tool], all: [tool]).completed, 0)
        XCTAssertEqual(m.toolCounts(visible: [tool], all: [tool]).total, 1)
    }

    func testNextRunResetsAndRejectsPriorRunCallbacks() {
        var m = ChatRunStatusMetrics()
        let previous = UUID(), current = UUID(), stream = UUID()
        let historical = AssistantBlock(kind: .text, content: "", toolStatus: .success)
        m.begin(run: previous, existingTools: [])
        m.record(run: previous, tokens: 80, estimated: false)
        m.finish(at: zero, tools: [historical])
        m.begin(run: current, existingTools: [historical])
        m.startStream(run: previous, stream: stream, at: zero)
        m.record(run: previous, tokens: 900, estimated: false)
        XCTAssertNil(m.output(now: zero).tokens)
        XCTAssertEqual(m.toolCounts(visible: [historical], all: [historical]).total, 0)
    }

    func testVerifiedLineDiffIncludesAppendReplacementAndNoOp() {
        XCTAssertEqual(FileToolIO.lineChanges(before: Data("a\n".utf8), after: Data("a\nb\n".utf8)),
                       FileToolIO.LineChanges(addedLines: 1, removedLines: 0))
        XCTAssertEqual(FileToolIO.lineChanges(before: Data("a\nb\n".utf8), after: Data("a\nc\n".utf8)),
                       FileToolIO.LineChanges(addedLines: 1, removedLines: 1))
        XCTAssertEqual(FileToolIO.lineChanges(before: Data("a\n".utf8), after: Data("a\n".utf8)),
                       FileToolIO.LineChanges(addedLines: 0, removedLines: 0))
        XCTAssertEqual(FileToolIO.lineChanges(before: Data(), after: Data("a\n".utf8)),
                       FileToolIO.LineChanges(addedLines: 1, removedLines: 0))
        XCTAssertNil(FileToolIO.lineChanges(before: nil, after: Data()))
    }

    func testCodeChangeEvidenceDeduplicatesAndFreezes() {
        var m = ChatRunStatusMetrics()
        let run = UUID()
        let tool = AssistantBlock(kind: .fileEditTool(path: "a.swift"), content: "",
                                  toolStatus: .success, toolUseId: "edit")
        m.begin(run: run, existingTools: [])
        XCTAssertEqual(m.codeChanges(for: [])?.addedLines, 0)
        XCTAssertNil(m.codeChanges(for: [tool]))
        m.recordCodeChange(run: run, tool: "edit", change: .init(addedLines: 2, removedLines: 1), succeeded: true)
        m.recordCodeChange(run: run, tool: "edit", change: .init(addedLines: 99, removedLines: 99), succeeded: true)
        XCTAssertEqual(m.codeChanges(for: [tool])?.addedLines, 2)
        m.finish(at: zero, tools: [tool])
        m.recordCodeChange(run: run, tool: "late", change: .init(addedLines: 99, removedLines: 99), succeeded: true)
        XCTAssertEqual(m.codeChanges(for: [])?.removedLines, 1)
        m.begin(run: UUID(), existingTools: [tool])
        XCTAssertEqual(m.codeChanges(for: [])?.addedLines, 0)
        let shell = AssistantBlock(kind: .shellTool(command: "script"), content: "", toolStatus: .success)
        XCTAssertNil(m.codeChanges(for: [shell]))
    }

    func testCompactionRetainsObservedRealToolsWithoutDuplication() {
        var m = ChatRunStatusMetrics()
        let tool = AssistantBlock(kind: .text, content: "", toolStatus: .success)
        m.begin(run: UUID(), existingTools: [])
        m.observeTools([tool, tool])
        XCTAssertEqual(m.toolCounts(visible: [], all: []).total, 1)
        XCTAssertEqual(m.toolCounts(visible: [], all: []).completed, 1)
    }
}
