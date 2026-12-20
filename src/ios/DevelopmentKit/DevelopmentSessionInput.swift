// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Darwin
import ApelinProtocol

/// Identity is not supplied by argv/JSON. Context 0/unknown CLI callers fail
/// closed; manual settings UI has one stable, distinct local-user principal.
enum DevelopmentCaller: Hashable, Sendable {
    case chat(context: UInt64, sessionID: String)
    case manualUser
    case unscopedCLI

    var displayName: String {
        switch self {
        case let .chat(context, sessionID): return "助手会话 \(sessionID)（fs_context \(context)）"
        case .manualUser: return "开发中心手动操作"
        case .unscopedCLI: return "未识别会话的命令行（无权限）"
        }
    }
}

struct DevelopmentProjectGrantKey: Hashable, Sendable {
    let caller: DevelopmentCaller
    let projectName: String
    let projectID: String
}

/// The app's own cross-session storage and the folders the user mounted:
/// `/var/minis/shared`, `/var/minis/memory`, `/var/minis/skills`,
/// `/var/minis/transfers` and one entry per active `/var/minis/mounts/<name>`.
/// These are READ-ONLY by contract. Nothing here is another chat's private data
/// (the four per-chat buckets stay behind DevelopmentSessionInput.open) and
/// nothing here is ever created, truncated, renamed or deleted, no file is
/// copied, and the only operation that may take one of these paths is
/// nativeFileRead's descriptor paging. `/var/minis/transfers` holds files a
/// chat explicitly published for another one to read — the receiving chat is
/// meant to read them, which is exactly why it is on this list rather than in
/// the per-chat buckets.
enum DevelopmentReadOnlyRoots {
    /// Guest prefixes a caller may name. `/var/minis/mounts` is matched per
    /// mount below, against that mount's own app-resolved host directory, so a
    /// mount name is never resolved through the fakefs symlink.
    static let guestPrefixes = [AIChatViewModel.minisSharedLinuxDir, AIChatViewModel.minisMemoryLinuxDir,
                                AIChatViewModel.minisSkillsLinuxDir, AIChatViewModel.minisMountsLinuxDir,
                                AIChatViewModel.minisTransfersLinuxDir]

    /// A 2 GiB shared file is readable page by page; it is refused above that
    /// rather than copied anywhere. The page itself is capped at 256 KiB by
    /// NativeFileReadRequest.maximumLength, so memory never scales with size.
    static let maximumBytes: UInt64 = 2 * 1024 * 1024 * 1024

    /// Lexical check only: does this argument name a global read-only root? The
    /// opener still re-validates every component, so a "yes" here only picks the
    /// read-only path — it never widens what may be opened. Host-spelling
    /// arguments are not claimed here and stay refused by the session opener.
    static func claims(_ path: String) -> Bool {
        let normalized = path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path
        return guestPrefixes.contains { normalized == $0 || normalized.hasPrefix($0 + "/") }
    }

    /// (guest prefix, host directory) for the roots that exist right now. A
    /// missing directory or an inactive mount is simply absent; it is never a
    /// reason to fall back to the fakefs shadow, a session directory or another
    /// location. The mount table is read only when the argument actually names
    /// the mounts namespace, so the shared/memory/skills reads stay on the
    /// caller's thread.
    static func available(for path: String) -> [(guest: String, host: URL)] {
        var roots: [(guest: String, host: URL)] = [
            (AIChatViewModel.minisSharedLinuxDir, AIChatViewModel.minisSharedPersistentDir),
            (AIChatViewModel.minisMemoryLinuxDir, AIChatViewModel.minisMemoryPersistentDir),
            (AIChatViewModel.minisSkillsLinuxDir, AIChatViewModel.minisSkillsPersistentDir),
            (AIChatViewModel.minisTransfersLinuxDir, DevelopmentTransferStore.baseURL),
        ]
        let mounts = AIChatViewModel.minisMountsLinuxDir
        guard path.hasPrefix(mounts + "/") else { return roots }
        for mount in activeMounts() where validMountName(mount.name) {
            roots.append((mounts + "/" + mount.name, mount.url))
        }
        return roots
    }

    /// A mount name is one path component and may not be hidden or a dot
    /// component: it becomes the guest prefix's last element and one openat.
    private static func validMountName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\\")
            && !name.contains("\0") && name != "." && name != ".."
    }

    /// Snapshot of the user's mounted folders (name, host root). The manager is
    /// @MainActor, and this is reached from the main actor as well as from
    /// background bridges, so the hop is made only when one is needed.
    private static func activeMounts() -> [(name: String, url: URL)] {
        if Thread.isMainThread { return MainActor.assumeIsolated { mountRootsOnMain() } }
        var snapshot: [(name: String, url: URL)] = []
        DispatchQueue.main.sync { snapshot = mountRootsOnMain() }
        return snapshot
    }

    @MainActor
    private static func mountRootsOnMain() -> [(name: String, url: URL)] {
        let manager = MountedFoldersManager.shared
        return manager.entries.compactMap { entry in
            guard let url = manager.resolvedURL(for: entry.id) else { return nil }
            return (entry.name, url)
        }
    }
}

/// MinisFsRouter is an @unchecked Sendable, NSLock-backed synchronous class,
/// NOT @MainActor/an actor. Its sid/hostURL methods need no main-queue hop.
/// The captured context is resolved once into the ticket; no current-chat or
/// fakefs/NSHomeDirectory fallback is ever used for input path resolution.
enum DevelopmentSessionInput {
    static func open(_ path: String, ticket: MinisDevRequest,
                     maximumBytes: UInt64 = 2 * 1024 * 1024 * 1024) throws -> OwnedDescriptor {
        try ticket.check()
        guard let sid = ticket.sessionID, ticket.fsContext != 0,
              MinisFsRouter.shared.sid(for: ticket.fsContext) == sid,
              !path.contains("\0"),
              let workspace = MinisFsRouter.shared.hostURL(forGuest: "/var/minis/workspace", sid: sid),
              let attachments = MinisFsRouter.shared.hostURL(forGuest: "/var/minis/attachments", sid: sid),
              let offloads = MinisFsRouter.shared.hostURL(forGuest: "/var/minis/offloads", sid: sid),
              let browser = MinisFsRouter.shared.hostURL(forGuest: "/var/minis/browser", sid: sid),
              let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else {
            throw MinisDevFailure(code: "unscoped_caller", message: "Input requires an identified issuing chat and its routed workspace/attachments/offloads/browser; context 0 or unknown contexts are denied.")
        }
        return try ticket.local(mutation: false) {
            let fd = minis_dev_open_session_input(path, library.path, workspace.path, attachments.path, offloads.path, browser.path, maximumBytes)
            guard fd >= 0 else {
                let saved = errno
                throw MinisDevFailure(code: "unsafe_input", message: "Cannot open this chat's routed input: \(String(cString: strerror(saved)))", details: ["errno": saved])
            }
            return OwnedDescriptor(adopting: fd)
        }
    }

    /// Read-only descriptor for a file under the global read-only roots. The
    /// caller must still be an identified chat with its own live fs_context: the
    /// global roots are cross-session storage, not a way around session identity,
    /// and this entry point never returns a writable descriptor. The file is not
    /// copied — the caller pages it with pread — and nothing below the root may
    /// be a link, hidden, multi-link, a directory, a FIFO or a device.
    static func openReadOnly(_ path: String, ticket: MinisDevRequest,
                             maximumBytes: UInt64 = DevelopmentReadOnlyRoots.maximumBytes) throws -> OwnedDescriptor {
        try ticket.check()
        guard let sid = ticket.sessionID, ticket.fsContext != 0,
              MinisFsRouter.shared.sid(for: ticket.fsContext) == sid,
              !path.isEmpty, !path.contains("\0") else {
            throw MinisDevFailure(code: "unscoped_caller", message: "Read-only shared input requires an identified issuing chat with a live fs_context; context 0 or unknown contexts are denied.")
        }
        let roots = DevelopmentReadOnlyRoots.available(for: path)
        guard !roots.isEmpty else {
            throw MinisDevFailure(code: "unsafe_input", message: "No global read-only root is available right now; nothing was opened.")
        }
        return try ticket.local(mutation: false) {
            // The C ABI needs NUL-terminated strings that outlive the call; one
            // strdup per guest/host pair is freed as soon as the fd is returned.
            var guests: [UnsafeMutablePointer<CChar>?] = []
            var hosts: [UnsafeMutablePointer<CChar>?] = []
            defer { for pointer in guests + hosts { free(pointer) } }
            var entries: [minis_dev_readonly_root] = []
            for root in roots {
                guard let guest = strdup(root.guest), let host = strdup(root.host.path) else {
                    throw MinisDevFailure(code: "file_error", message: "Cannot snapshot the read-only roots; nothing was opened.")
                }
                guests.append(guest)
                hosts.append(host)
                entries.append(minis_dev_readonly_root(guest: UnsafePointer(guest), host: UnsafePointer(host)))
            }
            let fd = minis_dev_open_readonly_input(path, entries, entries.count, maximumBytes)
            guard fd >= 0 else {
                let saved = errno
                throw MinisDevFailure(code: saved == EFBIG ? "file_too_large" : "unsafe_input",
                                      message: "Cannot read this shared file (\(String(cString: strerror(saved)))). Only existing regular, single-link, non-hidden files under /var/minis/shared, /var/minis/memory, /var/minis/skills or an active /var/minis/mounts/<name> are readable; nothing is written or copied.",
                                      details: ["errno": saved, "readOnly": true])
            }
            return OwnedDescriptor(adopting: fd)
        }
    }
}
