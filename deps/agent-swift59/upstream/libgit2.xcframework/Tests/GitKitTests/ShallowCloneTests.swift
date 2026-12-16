import Foundation
import GitKit
import XCTest

// These talk to github.com: what they prove is that TLS through
// SecureTransport, the smart HTTP transport and shallow negotiation all made
// it into the archive, which nothing short of a real fetch can show.
final class ShallowCloneTests: XCTestCase {
    static let url = "https://github.com/libgit2/TestGitRepository.git"
    // A merge commit: at depth 1 both of its parents are cut off, so a clone
    // that ignored the depth would be visible in the history count.
    static let branch = "first-merge"
    static let tip = "0966a434eb1a025db6b71485ab63a3bfbea520b6"

    override class func setUp() {
        super.setUp()
        git_libgit2_init()
    }

    override class func tearDown() {
        git_libgit2_shutdown()
        super.tearDown()
    }

    private func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitKitTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func lastError() -> String {
        guard let error = git_error_last(), let message = error.pointee.message else {
            return "no libgit2 error"
        }
        return String(cString: message)
    }

    func testFeatures() {
        let features = git_libgit2_features()
        XCTAssertNotEqual(features & Int32(GIT_FEATURE_HTTPS.rawValue), 0, "HTTPS")
        XCTAssertNotEqual(features & Int32(GIT_FEATURE_SSH.rawValue), 0, "SSH")
        XCTAssertNotEqual(features & Int32(GIT_FEATURE_THREADS.rawValue), 0, "threads")
    }

    func testShallowCloneOfOneBranch() throws {
        let destination = temporaryDirectory()
        var progressCalls = 0
        let result = try ShallowClone.run(
            url: Self.url,
            branch: Self.branch,
            into: destination,
            progress: { _ in
                progressCalls += 1
                return true
            }
        )
        guard let repository = result else {
            return XCTFail("clone failed: \(lastError())")
        }
        defer { git_repository_free(repository) }

        XCTAssertEqual(git_repository_is_shallow(repository), 1)
        XCTAssertGreaterThan(progressCalls, 0)

        // HEAD is the requested branch, at its tip.
        var head: OpaquePointer?
        XCTAssertEqual(git_repository_head(&head, repository), 0, lastError())
        defer { git_reference_free(head) }
        XCTAssertEqual(String(cString: git_reference_shorthand(head)), Self.branch)
        var tip = git_oid()
        git_oid_cpy(&tip, git_reference_target(head))
        var hex = [CChar](repeating: 0, count: Int(GIT_OID_MAX_HEXSIZE) + 1)
        git_oid_tostr(&hex, hex.count, &tip)
        XCTAssertEqual(String(cString: hex), Self.tip)

        // Depth 1: the walk from HEAD ends at HEAD.
        var walk: OpaquePointer?
        XCTAssertEqual(git_revwalk_new(&walk, repository), 0)
        defer { git_revwalk_free(walk) }
        XCTAssertEqual(git_revwalk_push_head(walk), 0)
        var commits = 0
        var oid = git_oid()
        while git_revwalk_next(&oid, walk) == 0 {
            commits += 1
        }
        XCTAssertEqual(commits, 1)

        // One branch: the only remote-tracking ref is the one asked for.
        var names = git_strarray()
        XCTAssertEqual(git_reference_list(&names, repository), 0)
        defer { git_strarray_dispose(&names) }
        let refs = (0 ..< names.count).map { String(cString: names.strings[$0]!) }
        XCTAssertEqual(
            refs.filter { $0.hasPrefix("refs/remotes/") }.sorted(),
            ["refs/remotes/origin/\(Self.branch)"]
        )
        XCTAssertTrue(refs.filter { $0.hasPrefix("refs/tags/") }.isEmpty, "\(refs)")

        // And the work tree is checked out.
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent("master.txt").path
        ))
    }

    func testCancelFromProgress() throws {
        let destination = temporaryDirectory()
        let result = try ShallowClone.run(
            url: Self.url,
            branch: Self.branch,
            into: destination,
            progress: { _ in false }
        )
        XCTAssertNil(result)
        XCTAssertEqual(ShallowClone.lastCode, GIT_EUSER.rawValue)
    }
}

/// The calling pattern a consumer needs: depth 1, one branch, progress that can
/// cancel. Kept in the test target so it is exercised, not just documented.
enum ShallowClone {
    struct Progress {
        var receivedObjects: Int
        var totalObjects: Int
        var receivedBytes: Int
    }

    private final class Context {
        let branch: String
        let progress: (Progress) -> Bool
        init(branch: String, progress: @escaping (Progress) -> Bool) {
            self.branch = branch
            self.progress = progress
        }
    }

    static var lastCode: Int32 = 0

    /// Returns the open repository, or nil when libgit2 failed or the progress
    /// handler returned false; `lastCode` then holds the error code
    /// (`GIT_EUSER` for a cancel).
    static func run(
        url: String,
        branch: String,
        into directory: URL,
        progress: @escaping (Progress) -> Bool
    ) throws -> OpaquePointer? {
        let context = Context(branch: branch, progress: progress)
        let payload = Unmanaged.passUnretained(context).toOpaque()

        var options = git_clone_options()
        git_clone_options_init(&options, UInt32(GIT_CLONE_OPTIONS_VERSION))
        options.fetch_opts.depth = 1
        options.fetch_opts.download_tags = GIT_REMOTE_DOWNLOAD_TAGS_NONE
        options.fetch_opts.callbacks.payload = payload
        options.fetch_opts.callbacks.transfer_progress = { stats, payload in
            let context = Unmanaged<Context>.fromOpaque(payload!).takeUnretainedValue()
            let stats = stats!.pointee
            let keepGoing = context.progress(Progress(
                receivedObjects: Int(stats.received_objects),
                totalObjects: Int(stats.total_objects),
                receivedBytes: Int(stats.received_bytes)
            ))
            // libgit2 hands back whatever a callback returns; GIT_EUSER is the
            // code it reserves for "the caller stopped this".
            return keepGoing ? 0 : GIT_EUSER.rawValue
        }
        // libgit2 1.9 has no single-branch flag; a remote whose only refspec
        // names the one branch is how `git clone --single-branch` is spelled.
        options.remote_cb_payload = payload
        options.remote_cb = { remote, repository, name, url, payload in
            let context = Unmanaged<Context>.fromOpaque(payload!).takeUnretainedValue()
            let refspec = "+refs/heads/\(context.branch):refs/remotes/origin/\(context.branch)"
            return git_remote_create_with_fetchspec(remote, repository, name, url, refspec)
        }

        var repository: OpaquePointer?
        let code = withExtendedLifetime(context) {
            branch.withCString { branchName in
                options.checkout_branch = branchName
                return git_clone(&repository, url, directory.path, &options)
            }
        }
        lastCode = code
        return code == 0 ? repository : nil
    }
}
