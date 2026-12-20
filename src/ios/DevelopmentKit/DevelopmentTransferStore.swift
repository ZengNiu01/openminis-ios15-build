// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation

/// Read-only cross-chat hand-off storage.
///
/// A chat's own buckets (`/var/minis/{attachments,workspace,offloads,browser}`)
/// are per-session: the guest path carries no session identity, so the very same
/// string resolves to a different host directory inside another chat. Quoting
/// one of those paths when handing work to another project therefore points at
/// the wrong place — that is why a hand-off needs its own namespace.
///
/// Publishing puts a file at
/// `<Library>/MinisChat/minis/transfers/<capability>/<name>` and answers with
/// `/var/minis/transfers/<capability>/<name>`. That prefix is routed globally by
/// `MinisFsRouter` (no session id), so every chat reads it with the ordinary file
/// tools, and it is never a writable location for a session.
///
/// The publish is a hard link: the capability directory shares the source inode,
/// so no bytes are copied and the reference keeps working after the source chat
/// is deleted. Only when the filesystem refuses a hard link (different volume,
/// protected source) does it fall back to a copy, and the caller is told which
/// one happened.
final class DevelopmentTransferStore: @unchecked Sendable {
    static let shared = DevelopmentTransferStore()

    /// Guest prefix every published file lives under.
    static let linuxDir = AIChatViewModel.minisTransfersLinuxDir

    /// How long a published file stays readable. Long enough for the receiving
    /// chat to finish its work, short enough that the directory cannot grow
    /// forever on a device that hands work over often.
    static let lifetime: TimeInterval = 30 * 24 * 60 * 60

    static var baseURL: URL {
        AIChatViewModel.minisPersistentBase.appendingPathComponent("transfers", isDirectory: true)
    }

    /// A capability nobody can guess: the only thing separating "another chat
    /// can read this file" from "another chat can read a file it was never
    /// given". 128 random bits, never a counter or a session id.
    static func newCapability() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    struct Grant {
        let capability: String
        let name: String
        /// Guest path the receiving chat can open with any file tool.
        let guestPath: String
        let sourcePath: String
        /// False when the filesystem refused a hard link and the file had to
        /// be copied.
        let hardLinked: Bool
    }

    enum Failure: LocalizedError {
        case missingSource(String)
        case couldNotPublish(String)

        var errorDescription: String? {
            switch self {
            case .missingSource(let path):
                return "This chat has no readable file at \(path)."
            case .couldNotPublish(let path):
                return "Could not publish \(path) for another chat to read."
            }
        }
    }

    /// Publishes every readable file among `guestPaths`, resolved against the
    /// chat that is handing the work over, and returns one grant per file.
    /// Throws before creating anything when a path cannot be read: a partial
    /// hand-off that silently lost a file is worse than a refusal.
    @discardableResult
    func publish(guestPaths: [String], sourceSID: String) throws -> [Grant] {
        guard !guestPaths.isEmpty else { return [] }
        let fm = FileManager.default
        // Resolve everything first so a bad path leaves no half-published dir.
        let resolved = try guestPaths.map { (guest: $0, url: try resolve($0, sourceSID: sourceSID)) }

        prune()
        let capability = Self.newCapability()
        let directory = Self.baseURL.appendingPathComponent(capability, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        var grants: [Grant] = []
        for entry in resolved {
            let name = uniqueName(entry.url.lastPathComponent, in: directory)
            let target = directory.appendingPathComponent(name)
            let linked = link(entry.url.path, target.path) == 0
            if !linked {
                do { try fm.copyItem(at: entry.url, to: target) }
                catch { throw Failure.couldNotPublish(entry.guest) }
            }
            grants.append(Grant(capability: capability,
                                name: name,
                                guestPath: Self.linuxDir + "/" + capability + "/" + name,
                                sourcePath: entry.url.path,
                                hardLinked: linked))
        }
        writeManifest(grants, sourceSID: sourceSID, in: directory)
        return grants
    }

    /// Drops capabilities past `lifetime`. Runs when publishing, so a device
    /// that keeps handing work over does not accumulate directories.
    func prune(olderThan age: TimeInterval = DevelopmentTransferStore.lifetime) {
        let fm = FileManager.default
        let base = Self.baseURL
        guard let entries = try? fm.contentsOfDirectory(
            at: base,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]) else { return }
        let cutoff = Date().addingTimeInterval(-age)
        for entry in entries {
            guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let modified: Date? = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            if let modified, modified < cutoff {
                try? fm.removeItem(at: entry)
            }
        }
    }

    // MARK: - Helpers

    /// A guest path under this chat's own buckets, or a host path the caller
    /// already holds (Shortcuts, the CLI's own temporary files).
    private func resolve(_ guest: String, sourceSID: String) throws -> URL {
        let fm = FileManager.default
        let candidate: URL
        if let routed = MinisFsRouter.shared.hostURL(forGuest: guest, sid: sourceSID) {
            candidate = routed
        } else if guest.hasPrefix("/") {
            candidate = URL(fileURLWithPath: guest)
        } else {
            throw Failure.missingSource(guest)
        }
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            throw Failure.missingSource(guest)
        }
        return candidate
    }

    private func uniqueName(_ raw: String, in directory: URL) -> String {
        let fm = FileManager.default
        let name = raw.isEmpty ? "file" : raw
        if !fm.fileExists(atPath: directory.appendingPathComponent(name).path) { return name }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        for index in 1...999 {
            let candidate = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
            if !fm.fileExists(atPath: directory.appendingPathComponent(candidate).path) {
                return candidate
            }
        }
        return UUID().uuidString + (ext.isEmpty ? "" : "." + ext)
    }

    private func writeManifest(_ grants: [Grant], sourceSID: String, in directory: URL) {
        let files: [[String: Any]] = grants.map {
            ["name": $0.name, "guest_path": $0.guestPath,
             "source_path": $0.sourcePath, "hard_linked": $0.hardLinked]
        }
        let manifest: [String: Any] = [
            "capability": directory.lastPathComponent,
            "source_session": sourceSID,
            "created_at": ISO8601DateFormatter().string(from: Date()),
            "files": files,
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: directory.appendingPathComponent("manifest.json"))
    }
}
