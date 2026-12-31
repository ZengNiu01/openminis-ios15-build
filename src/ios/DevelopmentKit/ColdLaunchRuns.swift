import Foundation

/// Local journal of live runs, not of all chats with a Resume button. Only
/// identifiers are stored. A new process snapshots the previous owners ONCE;
/// background/foreground cycles and changes of view cannot add candidates.
@MainActor
final class ColdLaunchRuns {
    struct Owner: Codable, Equatable {
        let session: String
        let project: String?
        let generation: UUID
    }

    struct Entry: Codable, Equatable {
        let owner: Owner
        let stamp: Date
        // An ordinary user tail, or the assistant ID assigned BEFORE dispatch.
        // In the second case only a matching, committed result batch can resume.
        let anchor: String
        let expectsResults: Bool

        /// An unanswered user turn must still be the *visible* user row.
        /// A tool batch can only continue past a complete set of results for
        /// the exact assistant whose ID was recorded before execution.
        func matches(tail: String, visibleUser: Bool, assistant: String?,
                     calls: [String], receipts: [String], partCount: Int) -> Bool {
            guard partCount > 0, !tail.isEmpty else { return false }
            if receipts.isEmpty { return !expectsResults && visibleUser && tail == anchor }
            guard !visibleUser, let assistant, !assistant.isEmpty,
                  (expectsResults ? assistant : tail) == anchor,
                  receipts.count == partCount, !calls.contains(""), Set(calls).count == calls.count else { return false }
            return calls.sorted() == receipts.sorted()
        }
    }

    private let file: URL
    private var saved: [String: Entry]
    private var owners: [String: Owner] = [:]
    private(set) var pending: [String: Entry]

    init(file: URL) {
        self.file = file
        let data = try? Data(contentsOf: file)
        let decoded = data.flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        let valid = decoded.filter { sid, run in
            !sid.isEmpty && !sid.hasPrefix("remote:") && sid == run.owner.session && !run.anchor.isEmpty
        }
        saved = valid
        pending = valid
    }

    var newestFirst: [Entry] { pending.values.sorted { $0.stamp > $1.stamp } }

    func start(session: String, project: String?) -> Owner {
        let owner = Owner(session: session, project: project, generation: UUID())
        owners[session] = owner
        pending[session] = nil
        if saved.removeValue(forKey: session) != nil { flush() }
        return owner
    }

    func checkpoint(_ owner: Owner, anchor: String?, expectsResults: Bool = false) {
        let sid = owner.session
        guard owners[sid] == owner else { return }
        guard let anchor, !anchor.isEmpty else {
            // A batch without a persistable assistant cannot be verified.
            if saved.removeValue(forKey: sid) != nil { flush() }
            return
        }
        if let old = saved[sid], old.anchor == anchor, old.expectsResults == expectsResults { return }
        saved[sid] = Entry(owner: owner, stamp: Date(), anchor: anchor, expectsResults: expectsResults)
        flush()
    }

    func finish(_ owner: Owner) {
        guard owners[owner.session] == owner else { return }
        owners[owner.session] = nil
        if saved.removeValue(forKey: owner.session) != nil { flush() }
    }

    @discardableResult
    func consume(_ entry: Entry) -> Bool {
        let sid = entry.owner.session
        guard pending[sid] == entry else { return false }
        pending[sid] = nil
        saved[sid] = nil
        return flush()
    }

    /// Tiny synchronous atomic replacement: no lifecycle callback is guaranteed
    /// for a crash or jetsam, and no delayed writer may undo a user's Stop.
    @discardableResult
    private func flush() -> Bool {
        do {
            if saved.isEmpty {
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            } else {
                try JSONEncoder().encode(saved).write(to: file, options: .atomic)
            }
            return true
        } catch {
            // A stale checkpoint would be worse than manual recovery.
            try? FileManager.default.removeItem(at: file)
            NSLog("[LaunchResume] Unable to save run checkpoints; falling back to manual recovery")
            return false
        }
    }
}
