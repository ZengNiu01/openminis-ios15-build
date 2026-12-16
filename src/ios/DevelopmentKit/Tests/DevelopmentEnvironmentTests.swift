// SPDX-License-Identifier: GPL-3.0-or-later
// Add to MinisUnitTests, NOT the app target. Authored for Xcode execution;
// source/parser checks in Linux do not execute XCTest or typecheck SwiftUI.
import XCTest
import ApelinCore
import ApelinProtocol
@testable import Minis

@MainActor final class DevelopmentEnvironmentTests: XCTestCase {
    private let taskID = TaskID("environment-fixture")
    private func event(_ seq: UInt64, _ kind: String, _ fields: [String: JSONValue] = [:]) -> TaskEvent {
        TaskEvent(seq: EventSeq(seq), kind: kind, payload: .object(fields))
    }
    private func batch(_ events: [TaskEvent], state: TaskState = .running, finished: Bool = false) -> TaskEventBatch {
        TaskEventBatch(taskID: taskID, events: events, state: state, lastSeq: events.last?.seq ?? .start, finished: finished)
    }
    func testNativeGrayReasonsAreIndependent() {
        let product = ToolchainCatalogProduct(productID: "p", version: "27.2", size: 1,
            supportsSwift: true, swiftUnavailableReason: "native Swift refusal")
        XCTAssertTrue(DevelopmentEnvironmentPolicy.canSetUp(product))
        XCTAssertFalse(DevelopmentEnvironmentPolicy.canSelectSwift(product))
        XCTAssertEqual(DevelopmentEnvironmentPolicy.components(for: product, swift: true, auxiliary: true), [.c, .auxiliary])
        var unsupported = product
        unsupported.unsupportedReason = "native CLT refusal"
        unsupported.swiftUnavailableReason = nil
        XCTAssertFalse(DevelopmentEnvironmentPolicy.canSetUp(unsupported))
        XCTAssertFalse(DevelopmentEnvironmentPolicy.canSelectSwift(unsupported))
        var absent = product
        absent.supportsSwift = nil; absent.swiftUnavailableReason = nil
        XCTAssertFalse(DevelopmentEnvironmentPolicy.canSelectSwift(absent))
    }
    func testCurrentRetargetAndSwiftSelfCheckDefineInstalledMark() {
        let product = ToolchainCatalogProduct(productID: "p", version: "27.2", size: 1, supportsSwift: true)
        var record = ToolchainRecord(id: "t", version: "27.2", components: [.init(kind: .c), .init(kind: .swift, selfCheckPassed: true)], origin: "p https://example.invalid/clt.pkg", retargetScheme: 3)
        XCTAssertTrue(DevelopmentEnvironmentPolicy.isInstalled(product, in: [record]))
        record.retargetScheme = 2
        XCTAssertFalse(DevelopmentEnvironmentPolicy.isInstalled(product, in: [record]))
        record.retargetScheme = 3
        record.components[1].selfCheckPassed = nil
        XCTAssertFalse(DevelopmentEnvironmentPolicy.isInstalled(product, in: [record]))
    }
    func testSDKCompatibilityUsesNativeVersionLimit() {
        var toolchain = ToolchainRecord(id: "t", version: "v", components: [], newestSDK: "18.2")
        let sdks = ["18.2.1", "18.5", "17.2"].map { SDKRecord(id: $0, canonicalName: "iPhoneOS" + $0, version: $0, path: "/fixture") }
        XCTAssertEqual(DevelopmentEnvironmentPolicy.compatibleSDKs(for: toolchain, in: sdks).map(\.version), ["18.2.1", "17.2"])
        toolchain.newestSDK = "18"
        XCTAssertEqual(DevelopmentEnvironmentPolicy.compatibleSDKs(for: toolchain, in: sdks).count, 3)
    }
    func testDuplicateSourcesStayDistinctAndBranchIsNotRewritten() {
        let source = SDKSourceStatus(name: "source", url: "https://example.invalid/sdks", enabled: true, branchPrefix: "sdk/", branches: ["sdk/iPhoneOS18.2"])
        let rows = DevelopmentEnvironmentSource.rows([source, source])
        XCTAssertEqual(rows.count, 2)
        XCTAssertNotEqual(rows[0].id, rows[1].id)
        XCTAssertEqual(rows[0].source.branches, ["sdk/iPhoneOS18.2"])
        XCTAssertEqual(DevelopmentEnvironmentPolicy.versionName(branch: "sdk/iPhoneOS18.2", prefix: "sdk/"), "18.2")
    }
    func testHTTPSValidationDoesNotAcceptCredentialsOrOtherSchemes() {
        XCTAssertNil(DevelopmentEnvironmentPolicy.validateHTTPS("http://example.invalid/a"))
        XCTAssertNil(DevelopmentEnvironmentPolicy.validateHTTPS("https://user:fixture@example.invalid/a"))
        XCTAssertNil(DevelopmentEnvironmentPolicy.validateHTTPS("file:///a"))
        XCTAssertEqual(DevelopmentEnvironmentPolicy.validateHTTPS(" https://example.invalid/a.tar.zst \n"), "https://example.invalid/a.tar.zst")
    }
    func testCursorReplayAndProgressDoNotMeanCompletion() throws {
        var value = DevelopmentEnvironmentTaskSnapshot(taskID: taskID)
        let first = event(1, "stage", ["stage": .string("downloading")])
        let progress = event(2, "progress", ["stage": .string("downloading"), "completed": .number(10), "total": .number(20)])
        try value.apply(batch([first, progress]))
        XCTAssertEqual(value.cursor, EventSeq(2))
        XCTAssertEqual(value.fraction, 0.5)
        XCTAssertFalse(value.finished)
        try value.apply(batch([first, progress]))
        XCTAssertEqual(value.events.count, 2)
        XCTAssertTrue(value.countsBytes)
    }
    func testGappedAndMismatchedBatchCannotAdvanceCursorOrPartialState() throws {
        var value = DevelopmentEnvironmentTaskSnapshot(taskID: taskID)
        XCTAssertThrowsError(try value.apply(batch([event(1, "stage", ["stage": .string("installing")]), event(3, "warning")])))
        XCTAssertEqual(value.cursor, .start)
        XCTAssertNil(value.stage)
        var wrong = batch([event(1, "stage")])
        wrong.taskID = TaskID("other")
        XCTAssertThrowsError(try value.apply(wrong))
        XCTAssertTrue(value.events.isEmpty)
    }
    func testEveryRealTerminalStateAndDrainFlag() throws {
        for state in [TaskState.succeeded, .failed, .cancelled, .interrupted] {
            var value = DevelopmentEnvironmentTaskSnapshot(taskID: taskID)
            let terminal = event(1, "state", ["state": .string(state.rawValue), "message": .string("native outcome")])
            try value.apply(batch([terminal], state: state))
            XCTAssertFalse(value.finished, "terminal state must still drain all events")
            try value.apply(TaskEventBatch(taskID: taskID, events: [], state: state, lastSeq: EventSeq(1), finished: true))
            XCTAssertTrue(value.finished)
            XCTAssertEqual(value.state, state)
            XCTAssertEqual(value.message, "native outcome")
        }
    }
    func testFinalStateResultPreservesFailingSelfTestCases() throws {
        let record = ToolchainRecord(id: "t", version: "v", components: [], selfTests: [.init(language: "Swift", architecture: "arm64", passed: false, detail: "native compile diagnostic")])
        var value = DevelopmentEnvironmentTaskSnapshot(taskID: taskID)
        let result = try JSONValue(encoding: record)
        try value.apply(batch([event(1, "state", ["state": .string("succeeded"), "result": .object(["toolchain": result])])], state: .succeeded, finished: true))
        XCTAssertEqual(value.toolchain?.selfTests?.first?.passed, false)
        XCTAssertEqual(value.toolchain?.selfTests?.first?.detail, "native compile diagnostic")
    }
    func testUnknownAndEmptyEventFieldsRemainVisibleWithoutIDCollisions() {
        let fields = DevelopmentEnvironmentField.flatten(.object(["a/b": .array([]), "a": .object(["b": .null]), "extra": .object([:])]))
        XCTAssertEqual(fields.count, 3)
        XCTAssertEqual(Set(fields.map(\.id)).count, 3)
    }
    func testTypedRequestsRoundTripActualCodableSources() throws {
        func roundTrip<R: OperationRequest>(_ request: R) throws {
            _ = try JSONValue(encoding: request).decode(R.self)
        }
        try roundTrip(ToolchainCatalogRequest())
        try roundTrip(ToolchainStatusRequest())
        try roundTrip(ToolchainSetupRequest(source: .appleCatalog(productID: "p"), components: [.c, .swift, .auxiliary]))
        try roundTrip(ToolchainSetupRequest(source: .package(DescriptorSlot(index: 0))))
        try roundTrip(ToolchainRemoveRequest(id: "t"))
        try roundTrip(ToolchainSelfTestRequest(id: "t"))
        try roundTrip(ToolchainSetDefaultRequest(id: "t"))
        try roundTrip(SDKListRequest(includeSources: true, readSources: true))
        let sources: [SDKSource] = [.repository(url: "https://example.invalid/sdk", branch: "sdk/iPhoneOS18.2"), .url("https://example.invalid/sdk.tar.xz"), .file(DescriptorSlot(index: 0)), .inbox(path: "iPhoneOS.sdk")]
        for source in sources {
            try roundTrip(SDKImportRequest(source: source))
        }
        try roundTrip(SDKRemoveRequest(id: "s"))
        try roundTrip(EnvironmentAttachRequest(taskID: taskID, afterSeq: EventSeq(9), waitMilliseconds: 20_000))
        try roundTrip(EnvironmentCancelRequest(taskID: taskID))
        try roundTrip(TransferInspectRequest(source: .file(DescriptorSlot(index: 0)), fileName: "file.apetc"))
        try roundTrip(TransferImportRequest(source: .inbox(path: "file.apesdk"), fileName: "file.apesdk", kind: .sdk))
        try roundTrip(TransferExportRequest(kind: .toolchain, id: "t"))
        let list = try JSONValue(encoding: SDKListRequest(includeSources: true, readSources: true))
        XCTAssertEqual(list["includeSources"]?.boolValue, true)
        XCTAssertEqual(list["readSources"]?.boolValue, true)
        let attach = try JSONValue(encoding: EnvironmentAttachRequest(taskID: taskID, afterSeq: EventSeq(9), waitMilliseconds: 20_000))
        XCTAssertEqual(attach["taskID"]?.stringValue, taskID.rawValue)
        XCTAssertEqual(attach["afterSeq"]?.doubleValue, 9)
    }
    func testFollowerContinuesAfterBatchAndCancellationAckIsNotTerminal() async {
        var cursors: [EventSeq] = []
        var cancelled = 0
        let model = DevelopmentEnvironmentTaskModel(handle: TaskHandle(taskID: taskID, kind: .environment), attach: { request in
            cursors.append(request.afterSeq)
            if request.afterSeq == .start { return self.batch([self.event(1, "stage", ["stage": .string("extracting")])]) }
            return self.batch([self.event(2, "state", ["state": .string("cancelled")])], state: .cancelled, finished: true)
        }, cancel: { _ in cancelled += 1; return Acknowledged() })
        await model.cancelRemote()
        XCTAssertEqual(cancelled, 1)
        XCTAssertFalse(model.snapshot.finished)
        XCTAssertTrue(model.cancelRequested)
        await model.follow()
        XCTAssertEqual(cursors, [.start, EventSeq(1)])
        XCTAssertTrue(model.snapshot.finished)
        XCTAssertEqual(model.snapshot.state, .cancelled)
    }
    func testLocalListenerCancellationNeverCancelsRemoteTask() async {
        var cancelled = 0
        let model = DevelopmentEnvironmentTaskModel(handle: TaskHandle(taskID: taskID, kind: .environment), attach: { _ in
            try await Task.sleep(nanoseconds: 10_000_000_000)
            throw CancellationError()
        }, cancel: { _ in cancelled += 1; return Acknowledged() })
        let local = Task { await model.follow() }
        await Task.yield()
        local.cancel()
        await local.value
        XCTAssertEqual(cancelled, 0)
        XCTAssertFalse(model.snapshot.finished)
        XCTAssertNil(model.problem)
    }
}
