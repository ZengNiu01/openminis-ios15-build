import ApelinCore
import ApelinProtocol
import CryptoKit
import Darwin
import Foundation

/// The files `toolHostCall` relays, each way, as copies the host makes: the
/// sender's descriptor is read whole and closed, the bytes go into a file
/// in a root-only directory that is unlinked the moment it is opened, and the
/// receiver gets a read-only descriptor to it. So the receiver never holds
/// the sender's open file (it could write it, or watch it change), no path
/// either side chose is opened, and nothing outlives the last descriptor.
///
/// Bounded: a regular file of at most `maximumBytes`, read to its end. A file
/// that grows past the bound while it is read is refused, not cut.
struct AttachmentCopies: Sendable {
    struct Copy {
        /// Read-only, to a file with no name.
        let descriptor: OwnedDescriptor
        let byteCount: Int
        /// `sha256:<hex>`.
        let sha256: String
    }

    let directory: URL

    /// Removes what a host that died between creating a copy and unlinking
    /// it left behind. Call once, before the first copy.
    func sweep() {
        let path = directory.path
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return }
        for name in names where name.hasPrefix("attachment.") {
            unlink(path + "/" + name)
        }
    }

    func copy(_ source: Int32, maximumBytes: Int) throws -> Copy {
        var info = stat()
        guard fstat(source, &info) == 0 else {
            throw ApelinError(.badRequest, "an attachment's descriptor is not open")
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw ApelinError(.badRequest, "an attachment is not a regular file")
        }
        guard info.st_size <= off_t(maximumBytes) else {
            throw ApelinError(
                .badRequest,
                "an attachment is \(info.st_size) bytes, over the \(maximumBytes)-byte limit",
            )
        }

        let (writer, reader) = try create()
        defer { close(writer) }
        do {
            var hash = SHA256()
            var buffer = [UInt8](repeating: 0, count: 256 * 1024)
            var offset = 0
            while true {
                let count = buffer.withUnsafeMutableBytes { pread(source, $0.baseAddress, $0.count, off_t(offset)) }
                if count < 0 {
                    if errno == EINTR {
                        continue
                    }
                    throw ApelinError(.badRequest, "an attachment cannot be read: \(String(cString: strerror(errno)))")
                }
                if count == 0 {
                    break
                }
                guard offset + count <= maximumBytes else {
                    throw ApelinError(
                        .badRequest,
                        "an attachment grew past the \(maximumBytes)-byte limit while it was read",
                    )
                }
                try buffer.withUnsafeBytes { raw in
                    let chunk = UnsafeRawBufferPointer(rebasing: raw[0 ..< count])
                    hash.update(bufferPointer: chunk)
                    var written = 0
                    while written < count {
                        let result = Darwin.write(writer, chunk.baseAddress! + written, count - written)
                        if result < 0 {
                            if errno == EINTR {
                                continue
                            }
                            throw ApelinError(
                                .unavailable,
                                "the attachment copy cannot be written: \(String(cString: strerror(errno)))",
                            )
                        }
                        written += result
                    }
                }
                offset += count
            }
            let digest = "sha256:" + hash.finalize().map { String(format: "%02x", $0) }.joined()
            return Copy(descriptor: reader, byteCount: offset, sha256: digest)
        } catch {
            reader.close()
            throw error
        }
    }

    /// A new file in `directory`, open for writing and, separately, read-only;
    /// unlinked before either is used.
    private func create() throws -> (Int32, OwnedDescriptor) {
        try prepareDirectory()
        var template = Array((directory.path + "/attachment.XXXXXX").utf8CString)
        let writer = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard writer >= 0 else {
            throw ApelinError(.unavailable, "no attachment copy can be made: \(String(cString: strerror(errno)))")
        }
        let path = String(cString: template)
        let reader = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        let failure = errno
        unlink(path)
        guard reader >= 0 else {
            close(writer)
            throw ApelinError(.unavailable, "no attachment copy can be made: \(String(cString: strerror(failure)))")
        }
        _ = fcntl(writer, F_SETFD, FD_CLOEXEC)
        _ = fchmod(writer, 0o400)
        return (writer, OwnedDescriptor(adopting: reader))
    }

    /// `directory` as a real directory of this user's, mode 0700, made if
    /// missing; a symlink or anything else there is refused.
    private func prepareDirectory() throws {
        let path = directory.path
        if mkdir(path, 0o700) != 0, errno != EEXIST {
            throw ApelinError(.unavailable, "\(path) cannot be made: \(String(cString: strerror(errno)))")
        }
        var info = stat()
        guard lstat(path, &info) == 0,
              info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(),
              info.st_mode & 0o077 == 0
        else {
            throw ApelinError(.unavailable, "\(path) is not a private directory of this process's user")
        }
    }
}

// MARK: - Minis dynamic extensions (toolHost attachment bytes, 1.15.16)

/// The Minis path into the copy machinery above, added without changing what
/// `copy(_:maximumBytes:)` already guarantees. The app is the sender here, so
/// the host checks its descriptor itself before anything is copied:
///
/// * a regular file (`S_IFREG`), so not a directory, device or FIFO;
/// * not a symlink — the app opens with `O_NOFOLLOW`, and `lstat` of the path
///   the descriptor names is checked as well, so a descriptor that resolves to
///   a link is refused rather than followed;
/// * at most `ToolHostBytesLimits.inputBytes` (50 MiB).
///
/// Nothing here opens a path either side chose: the descriptor is the one the
/// app opened read-only in its own routed session directory.
extension AttachmentCopies {
    /// `S_IFREG`, not a symlink, within the input bound. Returns the size.
    static func validateMinisInput(
        _ source: Int32,
        maximumBytes: Int = ToolHostBytesLimits.inputBytes,
    ) throws -> Int {
        var info = stat()
        guard fstat(source, &info) == 0 else {
            throw ApelinError(.badRequest, "the attachment's descriptor is not open")
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw ApelinError(.badRequest, "an attachment the app sent is not a regular file")
        }
        guard info.st_nlink >= 1 else {
            throw ApelinError(.badRequest, "an attachment the app sent has no directory entry")
        }
        // An fd cannot report S_IFLNK for a followed open, so the path the fd
        // names is checked too: a link there means the app handed out a
        // symlink, which is refused. A file already unlinked has no path left
        // to be a link, so ENOENT is not a refusal.
        var path = [CChar](repeating: 0, count: Int(PATH_MAX))
        if fcntl(source, F_GETPATH, &path) == 0 {
            var link = stat()
            if lstat(path, &link) == 0, link.st_mode & S_IFMT == S_IFLNK {
                throw ApelinError(.badRequest, "an attachment the app sent is a symbolic link")
            }
        }
        guard info.st_size <= off_t(maximumBytes) else {
            throw ApelinError(
                .badRequest,
                "an attachment is \(info.st_size) bytes, over the \(maximumBytes)-byte input limit",
            )
        }
        return Int(info.st_size)
    }

    /// Checks first (above), then relays the bytes as a read-only copy that
    /// outlives the sender's descriptor. `maximumBytes` is the extension
    /// protocol's tighter limit when it is smaller than the Minis bound.
    func copyMinisInput(
        _ source: Int32,
        maximumBytes: Int = ToolHostBytesLimits.inputBytes,
    ) throws -> Copy {
        let bound = min(maximumBytes, ToolHostBytesLimits.inputBytes)
        _ = try Self.validateMinisInput(source, maximumBytes: bound)
        return try copy(source, maximumBytes: bound)
    }
}
