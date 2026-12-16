// Optional Apple XCTest harness; not part of the app target and not executed
// by portable Python checks. Compile with a test target importing Minis.
import XCTest
import ApelinCore
import ApelinProtocol
@testable import Minis

final class DevelopmentPreparationFixtureTests: XCTestCase {
    private let original = Data("""
    {
      "projectID": "keep-project", "custom": [1, 2, 3],
      "environment": {
        "toolchain": { "id": "old-tools", "digest": "old-tools-digest", "keep": true },
        "sdk": { "id": "old-sdk", "digest": "old-sdk-digest" }
      }
    }
    """.utf8)

    func testBindingEditsFourStringsOnlyAndRetainsOriginalWhitespace() throws {
        let result = try DevelopmentProjectEnvironmentEdit.rebind(original,
            toolchain: ProjectComponentBinding(id: "new-tools", digest: "new-tools-digest"),
            sdk: ProjectComponentBinding(id: "new-sdk", digest: "new-sdk-digest"))
        let expected = String(decoding: original, as: UTF8.self)
            .replacingOccurrences(of: "old-tools", with: "new-tools")
            .replacingOccurrences(of: "old-sdk", with: "new-sdk")
        XCTAssertEqual(result.data, Data(expected.utf8))
        XCTAssertEqual(result.changed, ["toolchain", "sdk"])
    }

    func testIdenticalBindingsReturnOriginalBytesUnchanged() throws {
        let result = try DevelopmentProjectEnvironmentEdit.rebind(original,
            toolchain: ProjectComponentBinding(id: "old-tools", digest: "old-tools-digest"),
            sdk: ProjectComponentBinding(id: "old-sdk", digest: "old-sdk-digest"))
        XCTAssertEqual(result.data, original)
        XCTAssertTrue(result.changed.isEmpty)
    }

    func testDuplicateBindingFieldsAreRejectedInsteadOfAmbiguouslyEdited() {
        let malformed = Data(#"{"environment":{"toolchain":{"id":"one","id":"two","digest":"d"},"sdk":{"id":"s","digest":"d"}}}"#.utf8)
        XCTAssertThrowsError(try DevelopmentProjectEnvironmentEdit.rebind(malformed,
            toolchain: .init(id: "new", digest: "d"), sdk: .init(id: "new", digest: "d")))
    }

    func testMissingBindingIsNotInvented() {
        let workspace = Data(#"{"projectID":"workspace","kind":"workspace"}"#.utf8)
        XCTAssertThrowsError(try DevelopmentProjectEnvironmentEdit.rebind(workspace,
            toolchain: .init(id: "new", digest: "d"), sdk: .init(id: "new", digest: "d")))
    }

    func testProgressClearsOldTotalWhenStageChanges() {
        var progress = DevelopmentNativeTaskProgress()
        progress.apply(TaskEvent(seq: EventSeq(1), kind: "progress", payload: .object([
            "stage": .string("uploading"), "completed": .number(5), "total": .number(10)])))
        XCTAssertEqual(progress.fraction, 0.5)
        progress.apply(TaskEvent(seq: EventSeq(2), kind: "stage", payload: .object(["stage": .string("releasing")])))
        XCTAssertNil(progress.fraction)
        XCTAssertEqual(progress.reached, ["uploading", "releasing"])
    }

    func testUnknownTotalAndTerminalDrainRemainTruthful() {
        var progress = DevelopmentNativeTaskProgress()
        progress.apply(TaskEvent(seq: EventSeq(1), kind: "progress", payload: .object([
            "stage": .string("fetching"), "completed": .number(400)])))
        XCTAssertNil(progress.fraction)
        XCTAssertEqual(DevelopmentNativeTaskProgress.stateTitle("succeeded", finished: false), "正在收取最终结果")
        XCTAssertEqual(DevelopmentNativeTaskProgress.stateTitle("failed", finished: true), "任务失败")
    }
}
