import ApelinProtocol
import Darwin
import Foundation

/// Scoped reads and the app's manual protected edit: the host's own work
/// (Session/Files). CallerPolicy already keeps workers away from the
/// protected edit; a grant scope is refused to them in FileScopes too.
///
/// nativeFileRead is the ONE operation that also serves the app's global
/// read-only roots (shared/memory/skills and every active external mount).
/// It never learns a path: the app opens the file itself — read-only,
/// O_NOFOLLOW at every component, regular single-link files only — and sends
/// the descriptor. This handler pages it with pread, checks fstat before and
/// after, and answers bytes only: no host path, no device, no inode, and no
/// way to write, truncate, rename or create anything.
enum FilesHandler: DomainHandler {
    static func handle(_ request: HostRequest, host: SessionHost) async -> HostReply {
        switch request.operation {
        case .fileRead:
            return await fileRead(request, host: host)
        case .nativeFileRead:
            // Only the authenticated app opens session paths; workers must not
            // turn a descriptor read into another route to app-owned files.
            guard request.caller == .app else {
                return request.fail(ApelinError(.denied, "nativeFileRead belongs to the app"))
            }
            return await request.serve(NativeFileReadRequest.self) { read in
                try nativeFileRead(read, descriptors: request.descriptors)
            }
        case .protectedEditOpen:
            do {
                let open = try request.decode(ProtectedEditOpenRequest.self)
                let (response, descriptor) = try await host.editor.open(open)
                return (.success(request.requestID, response), [descriptor])
            } catch {
                return request.fail(error)
            }
        case .protectedEditCommit:
            return await request.serve(ProtectedEditCommitRequest.self) { commit in
                try await host.editor.commit(commit, descriptors: request.descriptors)
            }
        default:
            return request.fail(ApelinError(.badRequest, "\(request.operation.rawValue) is not a files operation"))
        }
    }

    private static func nativeFileRead(_ read: NativeFileReadRequest, descriptors: [OwnedDescriptor]) throws -> NativeFileReadResponse {
        guard read.input.index == 0, descriptors.count == 1,
              read.offset >= 0, read.length > 0, read.length <= NativeFileReadRequest.maximumLength,
              read.offset <= Int64.max - Int64(read.length) else {
            throw ApelinError(.badRequest, "nativeFileRead requires descriptor 0, a nonnegative offset and length 1...262144")
        }
        // One page per call: the allocation is bounded by length, never by the
        // file size, so a 2 GiB shared file costs one page and is never copied.
        let fd = descriptors[0].rawValue
        var before = stat()
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, flags & O_ACCMODE == O_RDONLY,
              fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_nlink == 1, before.st_size >= 0 else {
            throw ApelinError(.denied, "nativeFileRead requires one read-only single-link regular file")
        }
        // offset == size is a legal "confirm the end" page and answers zero
        // bytes; anything past the end is a client bug, not a silent empty page.
        guard read.offset <= Int64(before.st_size) else {
            throw ApelinError(.badRequest, "offset is past the end of the file")
        }
        let count = Int(min(Int64(read.length), max(0, Int64(before.st_size) - read.offset)))
        var data = Data(count: count)
        var total = 0
        try data.withUnsafeMutableBytes { bytes in
            while total < count {
                let amount = pread(fd, bytes.baseAddress!.advanced(by: total), count - total, off_t(read.offset + Int64(total)))
                if amount < 0 && errno == EINTR { continue }
                guard amount > 0 else {
                    throw ApelinError(.conflict, "input changed or could not be read; no partial result returned")
                }
                total += amount
            }
        }
        var after = stat()
        guard fstat(fd, &after) == 0,
              before.st_dev == after.st_dev, before.st_ino == after.st_ino,
              before.st_mode == after.st_mode, before.st_nlink == after.st_nlink,
              before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else {
            throw ApelinError(.conflict, "input changed during read; no result returned")
        }
        switch read.encoding {
        case .text:
            guard let text = String(data: data, encoding: .utf8) else {
                throw ApelinError(.badRequest, "range is not complete UTF-8; use encoding base64 for the same byte range")
            }
            return NativeFileReadResponse(offset: read.offset, bytesRead: total, size: Int64(before.st_size), encoding: .text, text: text)
        case .base64:
            return NativeFileReadResponse(offset: read.offset, bytesRead: total, size: Int64(before.st_size), encoding: .base64, base64: data.base64EncodedString())
        }
    }

    private static func fileRead(_ request: HostRequest, host: SessionHost) async -> HostReply {
        do {
            let read = try request.decode(FileReadRequest.self)
            let descriptor: OwnedDescriptor
            let path: String
            switch try host.scopes.resolve(read.scopeID, caller: request.caller) {
            case let .directory(directory):
                (descriptor, path) = try FileScopes.open(read.relativePath, inside: directory)
            case let .grant(id):
                guard read.relativePath.isEmpty || read.relativePath == "." else {
                    throw ApelinError(.badRequest, "a grant scope is one file; leave relativePath empty")
                }
                let granted = try await host.editor.grantedPath(id)
                (descriptor, path) = try FileScopes.openRegular(granted, inside: granted)
            }
            let response = FileReadResponse(
                descriptor: DescriptorSlot(index: 0),
                version: FileScopes.version(of: descriptor.rawValue),
                path: path,
            )
            return (.success(request.requestID, response), [descriptor])
        } catch {
            return request.fail(error)
        }
    }
}
