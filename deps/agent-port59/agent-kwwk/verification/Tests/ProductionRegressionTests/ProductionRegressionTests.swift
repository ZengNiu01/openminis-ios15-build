import XCTest
import Foundation
import Crypto
import NIOConcurrencyHelpers
import KWWKAuth
import KWWKAgent
import KWWKMCP
import ApelinAgent
import ApelinAgentWorker

final class ProductionRegressionTests: XCTestCase {
    func testRFC7636PKCEAndRandomInvariants() {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        XCTAssertEqual(PKCE.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        for _ in 0..<32 {
            let pair = PKCE.random()
            XCTAssertEqual(pair.verifier.count, 43)
            XCTAssertEqual(pair.challenge, PKCE.base64URL(Data(SHA256.hash(data: Data(pair.verifier.utf8)))))
            XCTAssertFalse(pair.verifier.contains("="))
        }
    }

    func testBM25OrderLimitDedupAndStableTies() {
        let ranker = ToolSearchRanker()
        let documents = [
            ToolSearchDocument(name: "first", text: "git repository clone"),
            ToolSearchDocument(name: "second", text: "git repository clone"),
            ToolSearchDocument(name: "image", text: "image encode webp")
        ]
        XCTAssertEqual(ranker.rank(query: "repository", documents: documents, limit: 5).map(\.name), ["first", "second"])
        XCTAssertEqual(ranker.rank(query: "repository", documents: documents, limit: 1).map(\.name), ["first"])
        XCTAssertEqual(ranker.rank(query: "repository repository", documents: documents, limit: 5),
                       ranker.rank(query: "repository", documents: documents, limit: 5))
        XCTAssertTrue(ranker.rank(query: "the and", documents: documents, limit: 5).isEmpty)
        XCTAssertTrue(ranker.rank(query: "git", documents: documents, limit: 0).isEmpty)
    }

    func testCancellationConcurrentExactlyOnceAndReentrantRead() {
        let token = CancellationHandle()
        let reasons = NIOLockedValueBox<[String?]>([])
        token.onCancel { reason in
            // callback runs outside token's lock; this read must not deadlock.
            XCTAssertTrue(token.isCancelled)
            reasons.withLockedValue { $0.append(reason) }
        }
        let removed = token.onCancel { _ in XCTFail("removed registration fired") }
        removed.cancel()
        DispatchQueue.concurrentPerform(iterations: 128) { _ in token.cancel(reason: "finished") }
        XCTAssertEqual(reasons.withLockedValue { $0.count }, 1)
        XCTAssertEqual(token.reason, "finished")
        let late = NIOLockedValueBox(0)
        token.onCancel { _ in late.withLockedValue { $0 += 1 } }
        XCTAssertEqual(late.withLockedValue { $0 }, 1)
        XCTAssertThrowsError(try token.throwIfCancelled()) { XCTAssertTrue($0 is CancellationError) }
    }

    func testAgentSessionPathValidationAndActorInitialization() async throws {
        XCTAssertFalse(SessionEventLog.isValidSessionID("../escape"))
        XCTAssertFalse(SessionEventLog.isValidSessionID(""))
        let id = UUID().uuidString
        XCTAssertTrue(SessionEventLog.isValidSessionID(id))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = try SessionEventLog(sessionsRoot: root, sessionID: id)
        let directory = await log.directory
        XCTAssertEqual(directory.lastPathComponent, id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("events.jsonl").path))
        await log.close()
        do {
            _ = try SessionEventLog(sessionsRoot: root, sessionID: "../escape")
            XCTFail("path traversal accepted")
        } catch SessionStoreError.invalidSessionID(let rejected) {
            XCTAssertEqual(rejected, "../escape")
        }
    }
}
