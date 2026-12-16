// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Darwin
import CryptoKit
import ApelinCore
import ApelinProtocol

/// Attachment bytes for dynamic extension tools (`toolHostCall`), app side.
///
/// Same shape as the host's `AttachmentCopies`: the sender's descriptor is read
/// whole, the bytes go into a file this process owns, and the receiver is given
/// a descriptor to that — never a path, and nothing outlives the last
/// descriptor. Both ways:
///
/// * **in** the app hands out a read-only descriptor to a file it opened in the
///   real ticket session's routed directory; the host copies it before the
///   extension sees anything.
/// * **out** the extension returns a descriptor, the host copies it, and the
///   app writes the bytes into a 0600 exclusive staging file it creates in the
///   routed directory, then publishes it with a same-directory `link()`.
///
/// The constraints this file implements, and where each is enforced:
///
/// 1. The tool JSON names a slot only — `{"index":0}` — and nothing else.
///    `slots(_:)` requires the exact key set `{index}` with a non-negative
///    integer, so a path, a session id, a host path, a container URL, an
///    authorization or entitlement field is refused before anything is opened.
///    The same allow-list discipline as `DevelopmentNativeInput`.
/// 2. Input: the app opens read-only, from the real ticket session, through
///    `DevelopmentSessionInput.open` (`O_RDONLY | O_NOFOLLOW`, `S_ISREG`,
///    `st_nlink == 1` in C), re-checks `S_IFREG` and the 50 MiB input bound
///    here, and the daemon checks the descriptor again with `fstat`
///    (`AttachmentCopies.validateMinisInput`).
/// 3. Output: a 0600 `O_EXCL` staging file in the session's routed directory,
///    written through the writable descriptor this file opened (never through a
///    path), published only after the extension returned normally, by `link()`
///    in the same directory — atomic, and never replacing an existing name —
///    with the staging name unlinked after. Over 50 MiB is refused and the
///    staging file deleted; a failure or a cancellation deletes it too.
/// 4. The model gets `{name, target, bytes, sha256, minis_url}`, with `target`
///    one of `attachments` / `workspace` and no descriptor or path.
/// 5. Publishing is keyed by the request id: the same id never publishes
///    twice, and an unknown outcome is never replayed (the caller keeps that
///    ledger; `publish` is pure and does not publish anything twice by itself).
/// 6. There is no general "any device path" entry point: the only input is a
///    descriptor the chat's routed `input_path` already produced, and the only
///    output directories are this session's `attachments` and `workspace`.
enum DevelopmentToolHostAttachments {
    static let maximumInputBytes = ToolHostBytesLimits.inputBytes
    static let maximumOutputBytes = ToolHostBytesLimits.outputBytes
    static let maximumSlots = ToolHostBytesLimits.maximumSlots
    /// Attempts at a non-colliding published name (`name`, `name-2`, …).
    private static let nameAttempts = 100
    private static let chunkBytes = 256 * 1024

    struct Slot: Equatable, Sendable {
        let index: Int
    }

    struct Published: Equatable, Sendable {
        let name: String
        let target: ToolHostAttachmentTarget
        let bytes: Int
        let sha256: String
        let minisURL: String

        /// Constraint 4: exactly these five keys reach the model.
        var json: [String: Any] {
            ["name": name, "target": target.rawValue, "bytes": bytes, "sha256": sha256, "minis_url": minisURL]
        }
    }

    // MARK: - Slots (constraint 1)

    /// `[{"index":0}]`, or `null`/absent for no slots. Nothing else is a slot:
    /// the exact key set is `{index}`, the value a non-negative integer below
    /// `maximumSlots`. A string, an object with any other key, a path-shaped
    /// value, a SID, a host path, a container URL or an authorization field is
    /// refused here, before any descriptor is opened or any call is sent.
    static func slots(_ value: JSONValue?) throws -> [Slot] {
        guard let value, value != .null else { return [] }
        guard case let .array(items) = value else {
            throw MinisDevFailure(code: "bad_request", message: "附件槽位必须是 {\"index\":N} 数组；路径、SID、host 路径、容器 URL、授权字段一律拒绝。")
        }
        guard items.count <= maximumSlots else {
            throw MinisDevFailure(code: "bad_request", message: "一次调用最多 \(maximumSlots) 个附件槽位。")
        }
        return try items.map { item in
            guard case let .object(fields) = item, Set(fields.keys) == ["index"],
                  let raw = fields["index"], case let .number(number) = raw,
                  number.isFinite, number >= 0, number < Double(maximumSlots),
                  number == number.rounded() else {
                throw MinisDevFailure(code: "bad_request", message: "附件槽位只接受 {\"index\":0} 形式的整数槽位；不接受路径、SID、host 路径、容器 URL 或授权字段。")
            }
            return Slot(index: Int(number))
        }
    }

    // MARK: - Input (constraint 2)

    /// Turns input slots into the descriptors this call carries, in slot order:
    /// `attachments[i].descriptor.index` is the position of `descriptors[i]`.
    ///
    /// `carried` is what the chat already opened read-only for this call
    /// (index 0 is the routed `input_path`), so a slot can only ever select one
    /// of those — the tool cannot name a file, and no path crosses the boundary.
    /// Each one is checked here (`S_IFREG`, 50 MiB) and again by the daemon.
    static func openInputs(
        _ slots: [Slot],
        carried: [OwnedDescriptor],
        ticket: MinisDevRequest
    ) throws -> (slots: [ToolHostAttachmentSlot], descriptors: [OwnedDescriptor]) {
        guard !slots.isEmpty else { return ([], []) }
        try ticket.check()
        guard ticket.sessionID != nil, ticket.fsContext != 0 else {
            throw MinisDevFailure(code: "unscoped_caller", message: "输入附件需要真实发起会话及其路由；未识别会话拒绝打开。")
        }
        var named = Set<Int>()
        var outgoing: [ToolHostAttachmentSlot] = []
        var descriptors: [OwnedDescriptor] = []
        for slot in slots {
            guard carried.indices.contains(slot.index), named.insert(slot.index).inserted else {
                throw MinisDevFailure(code: "bad_request", message: "输入槽位 \(slot.index) 没有对应的已路由只读描述符；一次调用只携带一个 input_path（槽位 0）。")
            }
            let source = carried[slot.index].rawValue
            var info = stat()
            guard fstat(source, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                throw MinisDevFailure(code: "unsafe_input", message: "输入附件必须是当前会话目录中的普通文件，不接受符号链接、目录或设备。")
            }
            guard info.st_size <= off_t(maximumInputBytes) else {
                throw MinisDevFailure(code: "attachment_too_large", message: "输入附件 \(info.st_size) 字节，超过 \(maximumInputBytes >> 20) MiB 上限；未提交调用。")
            }
            // A separate read-only handle per slot: the slot owns it, so closing
            // one slot's descriptor cannot close another's, and the host's copy
            // never holds the chat's original open file.
            let duplicate = dup(source)
            guard duplicate >= 0 else {
                throw MinisDevFailure(code: "unsafe_input", message: "无法为输入附件复制只读描述符：\(String(cString: strerror(errno)))")
            }
            _ = fcntl(duplicate, F_SETFD, FD_CLOEXEC)
            outgoing.append(ToolHostAttachmentSlot(descriptor: DescriptorSlot(index: slot.index), name: nil))
            descriptors.append(OwnedDescriptor(adopting: duplicate))
        }
        return (outgoing, descriptors)
    }

    // MARK: - Output (constraints 3 and 4)

    /// Publishes what the extension returned, in its order. Each file becomes
    /// `{name, target, bytes, sha256, minis_url}`; the name may gain a `-2`,
    /// `-3`… suffix rather than replace a file that already exists.
    ///
    /// Call this only after the extension returned normally: nothing here runs
    /// on an error, a timeout or a cancellation, and the staging file is
    /// removed in every failure path.
    static func publish(
        _ received: [ToolHostReceivedFile],
        target: ToolHostAttachmentTarget,
        ticket: MinisDevRequest
    ) throws -> [Published] {
        guard received.count <= maximumSlots else {
            throw MinisDevFailure(code: "invalid_response", message: "动态工具返回的附件超过 \(maximumSlots) 个，未发布。")
        }
        guard !received.isEmpty else { return [] }
        let directory = try routedDirectory(target, ticket: ticket)
        var rows: [Published] = []
        for file in received {
            let name = sanitized(file.attachment.name)
            // Local file I/O is a mutation: an unknown outcome is never replayed
            // by the runtime's recovery path (constraint 5).
            rows.append(try ticket.local(mutation: true) {
                try stage(file, directory: directory, guest: target.guest, name: name, target: target)
            })
        }
        return rows
    }

    /// Where a returned attachment goes: a slot named under `output` sends that
    /// returned file to `workspace` (it belongs with the project); everything
    /// else goes to `attachments`. Both are this session's routed folders, so
    /// the model never names a path and the target is never arbitrary.
    static func target(for index: Int, outputSlots: [Slot], risk: ToolRisk) -> ToolHostAttachmentTarget {
        if outputSlots.contains(where: { $0.index == index }) { return .workspace }
        return risk == .writesProject ? .workspace : .attachments
    }

    private static func routedDirectory(_ target: ToolHostAttachmentTarget, ticket: MinisDevRequest) throws -> String {
        try ticket.check()
        guard let sid = ticket.sessionID, ticket.fsContext != 0,
              MinisFsRouter.shared.sid(for: ticket.fsContext) == sid,
              let url = MinisFsRouter.shared.hostURL(forGuest: target.guest, sid: sid) else {
            throw MinisDevFailure(code: "unscoped_caller", message: "发布附件需要真实发起会话及其路由的 \(target.rawValue) 目录；未识别会话拒绝发布。")
        }
        return url.path
    }

    /// Creates the staging file, writes the bytes through the writable
    /// descriptor, checks size and SHA-256, then commits with `link()`.
    private static func stage(
        _ file: ToolHostReceivedFile,
        directory: String,
        guest: String,
        name: String,
        target: ToolHostAttachmentTarget
    ) throws -> Published {
        // 0600, exclusive, no symlink: a name this process made up, in this
        // session's own routed directory, that nothing else can have.
        let staging = directory + "/.toolhost-stage-" + UUID().uuidString.lowercased()
        let writer = open(staging, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard writer >= 0 else {
            throw MinisDevFailure(code: "publish_failed", message: "无法创建受控暂存文件：\(String(cString: strerror(errno)))")
        }
        var committed = false
        var writerOpen = true
        defer {
            if writerOpen { close(writer) }
            if !committed { _ = unlink(staging) }
        }
        do {
            var hash = SHA256()
            var buffer = [UInt8](repeating: 0, count: chunkBytes)
            var offset = 0
            while true {
                let count = buffer.withUnsafeMutableBytes {
                    pread(file.descriptor.rawValue, $0.baseAddress, $0.count, off_t(offset))
                }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw MinisDevFailure(code: "publish_failed", message: "无法读取动态工具返回的附件：\(String(cString: strerror(errno)))")
                }
                if count == 0 { break }
                guard offset + count <= maximumOutputBytes else {
                    throw MinisDevFailure(code: "attachment_too_large", message: "动态工具返回的附件超过 \(maximumOutputBytes >> 20) MiB，已拒绝并删除暂存文件。")
                }
                try buffer.withUnsafeBytes { raw in
                    let chunk = UnsafeRawBufferPointer(rebasing: raw[0 ..< count])
                    hash.update(bufferPointer: chunk)
                    var written = 0
                    while written < count {
                        let result = Darwin.write(writer, chunk.baseAddress! + written, count - written)
                        if result < 0 {
                            if errno == EINTR { continue }
                            throw MinisDevFailure(code: "publish_failed", message: "无法写入暂存文件：\(String(cString: strerror(errno)))")
                        }
                        written += result
                    }
                }
                offset += count
            }
            guard fsync(writer) == 0 || errno == EINVAL else {
                throw MinisDevFailure(code: "publish_failed", message: "暂存文件无法落盘：\(String(cString: strerror(errno)))")
            }
            close(writer)
            writerOpen = false
            let digest = "sha256:" + hash.finalize().map { String(format: "%02x", $0) }.joined()
            // Constraint 3 + the relay's own check: the bytes published are the
            // bytes the host said it copied, or nothing is published at all.
            guard file.attachment.byteCount == offset, file.attachment.sha256 == digest else {
                throw MinisDevFailure(code: "invalid_response", message: "附件字节数或 SHA-256 与 host 记录不一致，未发布。")
            }
            let finalName = try commit(staging, directory: directory, name: name)
            _ = unlink(staging)
            committed = true
            return Published(
                name: finalName,
                target: target,
                bytes: offset,
                sha256: digest,
                minisURL: "minis://" + String(guest.dropFirst("/var/minis/".count)) + "/" + percentEncoded(finalName)
            )
        } catch {
            throw error
        }
    }

    /// `link()` in the same directory: atomic, and `EEXIST` instead of
    /// replacing a file that is already there.
    private static func commit(_ staging: String, directory: String, name: String) throws -> String {
        for attempt in 1 ... nameAttempts {
            let candidate = attempt == 1 ? name : numbered(name, attempt)
            let path = directory + "/" + candidate
            if link(staging, path) == 0 { return candidate }
            if errno != EEXIST {
                throw MinisDevFailure(code: "publish_failed", message: "无法发布附件：\(String(cString: strerror(errno)))")
            }
        }
        throw MinisDevFailure(code: "publish_failed", message: "同名附件已存在 \(nameAttempts) 个，未覆盖任何文件。")
    }

    /// `report.pdf` + 2 → `report-2.pdf`; a name without a suffix keeps it.
    static func numbered(_ name: String, _ attempt: Int) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex, name.distance(from: dot, to: name.endIndex) <= 12 else {
            return name + "-\(attempt)"
        }
        return String(name[..<dot]) + "-\(attempt)" + String(name[dot...])
    }

    /// A file name, never a path: the last component of whatever the tool said,
    /// printable, no NUL, at most 96 UTF-8 bytes, never `.`/`..`/empty.
    static func sanitized(_ name: String?) -> String {
        let fallback = "toolhost-" + UUID().uuidString.lowercased().prefix(8)
        guard var value = name else { return fallback }
        for separator in ["/", "\\"] {
            if let last = value.split(separator: Character(separator), omittingEmptySubsequences: true).last {
                value = String(last)
            } else {
                return fallback
            }
        }
        let cleaned = value.unicodeScalars.filter { scalar in
            scalar.properties.isAlphabetic || scalar.properties.numericType != nil || "-._~+()[] ".unicodeScalars.contains(scalar)
        }
        var result = String(String.UnicodeScalarView(cleaned))
        result = result.trimmingCharacters(in: .whitespaces)
        while result.utf8.count > 96 {
            result.removeLast()
        }
        guard !result.isEmpty, result != ".", result != "..", !result.hasPrefix(".") else { return fallback }
        return result
    }

    /// Percent-encodes a file name for a `minis://` link; `/` is already gone.
    static func percentEncoded(_ name: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
    }
}

extension ToolHostAttachmentTarget {
    /// The guest path this target is routed as. Constraint 4: no other value.
    var guest: String {
        switch self {
        case .attachments: return "/var/minis/attachments"
        case .workspace: return "/var/minis/workspace"
        }
    }
}
