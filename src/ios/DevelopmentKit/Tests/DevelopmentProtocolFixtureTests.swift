// SPDX-License-Identifier: GPL-3.0-or-later
// Optional XCTest source; do NOT add to the app target. A test target that
// compiles DevelopmentKit may use @testable import Minis (actual app module).
import XCTest
import ApelinCore
import ApelinProtocol
@testable import Minis

final class DevelopmentProtocolFixtureTests: XCTestCase {
    private func decode<R: OperationRequest>(_ type: R.Type, _ value: JSONValue) throws {
        _ = try value.decode(type)
    }

    func testAllDiscoveryExamplesDecodeAsActualRequestTypes() throws {
        for entry in try DevelopmentOperations.entries() {
            try decode(entry.operation.requestType, entry.example)
        }
        XCTAssertTrue(JSONSerialization.isValidJSONObject(try DevelopmentOperations.schema()))
    }

    func testExpiredTicketNeverRunsQueuedMutation() throws {
        let ticket = MinisDevRequest(cli: false)
        ticket.expire()
        var executed = false
        XCTAssertThrowsError(try ticket.dispatch(.projectCreate) { executed = true })
        XCTAssertThrowsError(try ticket.local(mutation: true) { executed = true })
        XCTAssertFalse(executed)
    }

    func testScopedPathRejection() throws {
        for path in ["", "/etc/passwd", "..", "a/../b", "a//b", "a/./b", ".git/config", "a\0b", "a\\b"] {
            XCTAssertThrowsError(try DevelopmentProjectFiles.components(path), path)
        }
        XCTAssertEqual(try DevelopmentProjectFiles.components("Sources/Tweak.m"), ["Sources", "Tweak.m"])
        XCTAssertEqual(try DevelopmentProjectFiles.components(".", directory: true), [])
    }

    func testUntypedServicePreservesRealBackendRefusal() async throws {
        let service = ApelinService(transport: RefusingTransport())
        do {
            _ = try await service.sendUntyped(.hello, request: .object([:]))
            XCTFail("A real backend refusal must not become success")
        } catch let error as ApelinError {
            XCTAssertEqual(error.code, .denied)
            XCTAssertEqual(error.message, "fixture root approval refused")
        }
    }

    func testGrantKeysSeparateIssuingChatsAndManualUser() throws {
        let router = MinisFsRouter.shared
        let a = MinisDevRequest(cli: true, fsContext: router.context(for: "devkit-fixture-A"))
        let b = MinisDevRequest(cli: true, fsContext: router.context(for: "devkit-fixture-B"))
        let aAgain = MinisDevRequest(cli: true, fsContext: router.context(for: "devkit-fixture-A"))
        let user = MinisDevRequest(cli: false)
        func key(_ ticket: MinisDevRequest) -> DevelopmentProjectGrantKey {
            DevelopmentProjectGrantKey(caller: ticket.caller, projectName: "Example", projectID: "same-project")
        }
        let grants: Set<DevelopmentProjectGrantKey> = [key(a)]
        XCTAssertTrue(grants.contains(key(aAgain)))
        XCTAssertFalse(grants.contains(key(b)))
        XCTAssertFalse(grants.contains(key(user)))
        XCTAssertEqual(user.caller, MinisDevRequest(cli: false).caller)
        XCTAssertEqual(MinisDevRequest(cli: true, fsContext: 0).caller, .unscopedCLI)
        XCTAssertEqual(MinisDevRequest(cli: true, fsContext: UInt64.max).caller, .unscopedCLI)
    }

    func testRootOperationsAlwaysRequireFreshApproval() throws {
        for name in ["toolchainSetup", "sdkImport", "transferImport", "installPackage", "respring", "projectCreate", "buildStart"] {
            let entry = try XCTUnwrap(DevelopmentOperations.entries().first { $0.operation.rawValue == name })
            XCTAssertTrue(DevelopmentOperations.needsApproval(entry.operation, request: entry.example))
        }
        let nested = try JSONValue(encoding: ConfirmLoadedRequest(buildID: "b", targetID: "SpringBoard", trigger: .respring))
        XCTAssertTrue(DevelopmentOperations.needsApproval(.confirmLoaded, request: nested))
        let build = try XCTUnwrap(DevelopmentOperations.entries().first { $0.operation == .buildStart })
        XCTAssertFalse(build.keys.contains("approvedBuildDigest"))
    }
}

private struct RefusingTransport: ApelinTransport {
    func call(_ request: WireRequest, descriptors: [OwnedDescriptor]) async throws -> (WireReply, [OwnedDescriptor]) {
        (.failure(request.requestID, ApelinError(.denied, "fixture root approval refused")), [])
    }
}
