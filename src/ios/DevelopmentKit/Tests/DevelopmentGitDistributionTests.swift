// SPDX-License-Identifier: GPL-3.0-or-later
// Optional XCTest source. Test target only; NOT the application target.
// Fixtures below are provided for Xcode; they have not run in this Linux session.
import XCTest
import ApelinCore
import ApelinProtocol
@testable import Minis

final class DevelopmentGitDistributionTests: XCTestCase {
    func testLeaseEncodingHasBothExactCommitsAndNoBareForce() throws {
        let remote = String(repeating: "a", count: 40)
        let local = String(repeating: "b", count: 40)
        let request = GitPushRequest(projectID: "fixture", remote: "origin", branch: "main", forceWithLease: GitPushLease(expectedCommit: remote, localCommit: local))
        let json = try JSONValue(encoding: request)
        XCTAssertEqual(json["forceWithLease"]?["expectedCommit"]?.stringValue, remote)
        XCTAssertEqual(json["forceWithLease"]?["localCommit"]?.stringValue, local)
        XCTAssertNil(json["force"])
        XCTAssertNil(request.forceWithLease?.problem)
        XCTAssertNotNil(GitPushLease(expectedCommit: "short").problem)
    }
    func testResetRequestBindsPreviewURLLocalAndRemote() throws {
        let request = GitResetToRemoteRequest(projectID: "fixture", remote: "origin", branch: "main",
            expectedRemoteCommit: String(repeating: "a", count: 40), expectedHead: String(repeating: "b", count: 40), expectedURL: "https://example.test/repository.git")
        let json = try JSONValue(encoding: request)
        XCTAssertEqual(json["expectedURL"]?.stringValue, "https://example.test/repository.git")
        XCTAssertEqual(json["expectedHead"]?.stringValue, String(repeating: "b", count: 40))
        XCTAssertEqual(json["expectedRemoteCommit"]?.stringValue, String(repeating: "a", count: 40))
    }
    func testReleaseCarriesBuildDigestsAndShownTagCommit() throws {
        let digest = "sha256:" + String(repeating: "a", count: 64)
        let commit = String(repeating: "b", count: 40)
        let request = DistributionReleaseRequest(projectID: "fixture", repository: "fixture/package", files: ["/fixture/Builds/package.deb"], digests: [digest], tag: "v1.0.0", commit: commit)
        XCTAssertNil(request.problem)
        let value = try JSONValue(encoding: request)
        XCTAssertEqual(value["commit"]?.stringValue, commit)
        XCTAssertEqual(value["tag"]?.stringValue, "v1.0.0")
        XCTAssertTrue(DistributionPublishRequest.isDigest(digest))
        var missing = request
        missing.digests = []
        XCTAssertNotNil(missing.problem)
        XCTAssertNil(DistributionReleaseRequest.tag(forVersion: "1:2~beta"))
    }
    func testOriginalOperationCountsStayExact() {
        let git = AppOperation.allCases.filter { $0.rawValue.hasPrefix("git") }
        let distribution = AppOperation.allCases.filter { $0.rawValue.hasPrefix("distribution") }
        XCTAssertEqual(git.count, 23)
        XCTAssertEqual(distribution.count, 6)
    }
    func testDisplayRedactionDoesNotEchoSensitiveValues() {
        let display = DevelopmentGitJSON.textObject(["token": "fixture-private-value", "nested": ["authorization": "fixture-private-value"], "message": "Bearer fixture-private-value"])
        XCTAssertFalse(display.contains("fixture-private-value"))
        XCTAssertTrue(display.contains("redacted"))
    }
    func testArtifactSharingRefusesPathsOutsideBuilds() {
        XCTAssertThrowsError(try DevelopmentDistributionArtifacts.verify(path: "/etc/passwd", digest: "sha256:" + String(repeating: "a", count: 64)))
    }
}
