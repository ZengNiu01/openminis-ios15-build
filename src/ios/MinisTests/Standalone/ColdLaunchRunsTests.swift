// Foundation-only regression cases. Run with DevelopmentKit/ColdLaunchRuns.swift.
import Foundation

@main
struct ColdLaunchRunsTests {
    @MainActor static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("runs.json")
        let live = ColdLaunchRuns(file: file)
        let a = live.start(session: "a", project: "first")
        live.checkpoint(a, anchor: "u1")
        let b = live.start(session: "b", project: nil)
        live.checkpoint(b, anchor: "u2")
        let stopped = live.start(session: "c", project: "second")
        live.checkpoint(stopped, anchor: "u3")
        live.finish(stopped)
        live.checkpoint(stopped, anchor: "late")
        let old = live.start(session: "d", project: "first")
        live.checkpoint(old, anchor: "old")
        let replacement = live.start(session: "d", project: "second")
        live.checkpoint(replacement, anchor: "new")
        live.finish(old)
        live.checkpoint(old, anchor: "late")
        precondition(live.pending.isEmpty) // warm re-entry never revives live turns
        let noID = live.start(session: "e", project: nil)
        live.checkpoint(noID, anchor: "prior")
        live.checkpoint(noID, anchor: nil, expectsResults: true)
        live.checkpoint(b, anchor: "assistant2", expectsResults: true)
        let next = ColdLaunchRuns(file: file)
        precondition(Set(next.pending.keys) == ["a", "b", "d"])
        precondition(next.pending["d"]?.owner == replacement)
        let one = next.pending["a"]!
        let tools = next.pending["b"]!
        precondition(one.matches(tail: "u1", visibleUser: true, assistant: nil, calls: [], receipts: [], partCount: 1))
        precondition(!one.matches(tail: "different", visibleUser: true, assistant: nil, calls: [], receipts: [], partCount: 1))
        precondition(!one.matches(tail: "u1", visibleUser: false, assistant: nil, calls: [], receipts: [], partCount: 1))
        precondition(!tools.matches(tail: "u2", visibleUser: true, assistant: nil, calls: [], receipts: [], partCount: 1))
        precondition(tools.matches(tail: "r", visibleUser: false, assistant: "assistant2", calls: ["1", "2"], receipts: ["2", "1"], partCount: 2))
        precondition(!tools.matches(tail: "r", visibleUser: false, assistant: "old", calls: ["1"], receipts: ["1"], partCount: 1))
        precondition(!tools.matches(tail: "r", visibleUser: false, assistant: "assistant2", calls: ["1", "2"], receipts: ["1"], partCount: 1))
        precondition(!tools.matches(tail: "r", visibleUser: false, assistant: "assistant2", calls: ["1", "1"], receipts: ["1", "1"], partCount: 2))
        precondition(!tools.matches(tail: "r", visibleUser: false, assistant: "assistant2", calls: ["1"], receipts: ["1"], partCount: 2))
        precondition(next.consume(one))
        precondition(!next.consume(one))
        let newer = next.start(session: "b", project: nil)
        next.checkpoint(newer, anchor: "u4")
        precondition(!next.consume(tools))
        let again = ColdLaunchRuns(file: file)
        precondition(again.pending["b"]?.owner == newer && again.pending["a"] == nil)
        for entry in again.newestFirst { precondition(again.consume(entry)) }
        precondition(!FileManager.default.fileExists(atPath: file.path))
        try Data("bad json".utf8).write(to: file)
        precondition(ColdLaunchRuns(file: file).pending.isEmpty)
        print("ColdLaunchRuns tests passed")
    }
}
