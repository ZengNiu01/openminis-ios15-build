import Foundation

// Files: scoped reads answered with a read-only descriptor, and the app's
// manual protected edit (replace an existing regular file's contents, backup
// first, one grant per save). Workers may never call the protected edit.
// Served by the session host (Apelind/Dispatch/FilesHandler.swift).
//
// The protected edit, end to end:
//
// 1. `protectedEditOpen{path}` — the app's manual pick of a file inside the
//    bootstrap install root. The host canonicalises it, refuses what the
//    edit may never touch (a symlink, a hard-linked file, an executable, a
//    Mach-O, the package managers' own records, a file outside the install
//    root), and answers a read-only descriptor, the file's version and a
//    short-lived `grantID` bound to that file and that version.
// 2. `protectedEditCommit{grantID, contents, expectedVersion}` — the save.
//    The host checks the file is still the one it granted, backs the old
//    contents up to `~/Documents/dev.openminis.devkit/backups/`, and replaces the
//    contents atomically, keeping owner, group and mode. The grant is spent
//    whatever the outcome. A LaunchDaemons plist needs `confirmed: true`.

/// Identifies one version of a file: what the commit must still find.
public struct FileVersion: Codable, Sendable, Equatable {
    public var device: UInt64
    public var inode: UInt64
    public var size: Int64
    public var modified: Double
    public var sha256: String?

    public init(device: UInt64, inode: UInt64, size: Int64, modified: Double, sha256: String? = nil) {
        self.device = device
        self.inode = inode
        self.size = size
        self.modified = modified
        self.sha256 = sha256
    }
}

public struct FileReadRequest: OperationRequest {
    public typealias Response = FileReadResponse
    public static let operation = AppOperation.fileRead
    /// A scope the host resolves: a project ID (or `project:<name>`),
    /// `sdk:<id>`, `extension:<id>`, `agent-tools:<id>`, or `grant:<grantID>`
    /// from `protectedEditOpen` (app only; `relativePath` empty).
    public var scopeID: String
    public var relativePath: String

    public init(scopeID: String, relativePath: String) {
        self.scopeID = scopeID
        self.relativePath = relativePath
    }
}

public struct FileReadResponse: Codable, Sendable, Equatable {
    /// A read-only descriptor in the reply's descriptor list.
    public var descriptor: DescriptorSlot
    public var version: FileVersion
    /// The canonical path the scope resolved to.
    public var path: String

    public init(descriptor: DescriptorSlot, version: FileVersion, path: String) {
        self.descriptor = descriptor
        self.version = version
        self.path = path
    }
}

public struct ProtectedEditOpenRequest: OperationRequest {
    public typealias Response = ProtectedEditOpenResponse
    public static let operation = AppOperation.protectedEditOpen
    /// The file the user picked, absolute, inside the install root `hello`
    /// answered.
    public var path: String
    public init(path: String) {
        self.path = path
    }
}

public struct ProtectedEditOpenResponse: Codable, Sendable, Equatable {
    /// One save of this file at this version; expires after `expiresIn` seconds.
    public var grantID: String
    public var expiresIn: Int
    /// The current contents, read-only.
    public var descriptor: DescriptorSlot
    /// Canonical.
    public var path: String
    public var version: FileVersion
    /// True for a LaunchDaemons plist: the save shows a diff and asks once,
    /// and the commit carries `confirmed: true`.
    public var needsConfirmation: Bool
    /// Earlier backups of this file, newest first, to offer "restore".
    public var backups: [String]

    public init(
        grantID: String,
        expiresIn: Int,
        descriptor: DescriptorSlot,
        path: String,
        version: FileVersion,
        needsConfirmation: Bool = false,
        backups: [String] = []
    ) {
        self.grantID = grantID
        self.expiresIn = expiresIn
        self.descriptor = descriptor
        self.path = path
        self.version = version
        self.needsConfirmation = needsConfirmation
        self.backups = backups
    }
}

public struct ProtectedEditCommitRequest: OperationRequest {
    public typealias Response = ProtectedEditCommitResponse
    public static let operation = AppOperation.protectedEditCommit
    public var grantID: String
    /// The new contents, in the request's descriptor list…
    public var contents: DescriptorSlot?
    /// …or inline, base64, for a small file (the console has no descriptors).
    public var contentsBase64: String?
    public var expectedVersion: FileVersion
    /// Required for a file whose open answered `needsConfirmation`.
    public var confirmed: Bool

    public init(
        grantID: String,
        contents: DescriptorSlot?,
        contentsBase64: String? = nil,
        expectedVersion: FileVersion,
        confirmed: Bool = false
    ) {
        self.grantID = grantID
        self.contents = contents
        self.contentsBase64 = contentsBase64
        self.expectedVersion = expectedVersion
        self.confirmed = confirmed
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        grantID = try container.decode(String.self, forKey: .grantID)
        contents = try container.decodeIfPresent(DescriptorSlot.self, forKey: .contents)
        contentsBase64 = try container.decodeIfPresent(String.self, forKey: .contentsBase64)
        expectedVersion = try container.decode(FileVersion.self, forKey: .expectedVersion)
        confirmed = try container.decodeIfPresent(Bool.self, forKey: .confirmed) ?? false
    }
}

public struct ProtectedEditCommitResponse: Codable, Sendable, Equatable {
    public var version: FileVersion
    /// The backup under `~/Documents/dev.openminis.devkit/backups/`.
    public var backupID: String

    public init(version: FileVersion, backupID: String) {
        self.version = version
        self.backupID = backupID
    }
}

public extension ApelinService {
    /// The read-only descriptor comes back owned by the caller.
    func fileRead(scopeID: String, relativePath: String) async throws -> (FileReadResponse, OwnedDescriptor?) {
        let (response, descriptors) = try await sendReturningDescriptors(
            FileReadRequest(scopeID: scopeID, relativePath: relativePath)
        )
        return (
            response,
            descriptors.indices.contains(response.descriptor.index) ? descriptors[response.descriptor.index] : nil
        )
    }

    func protectedEditOpen(path: String) async throws -> (ProtectedEditOpenResponse, OwnedDescriptor?) {
        let (response, descriptors) = try await sendReturningDescriptors(ProtectedEditOpenRequest(path: path))
        return (
            response,
            descriptors.indices.contains(response.descriptor.index) ? descriptors[response.descriptor.index] : nil
        )
    }

    /// `contents` is sent as descriptor 0.
    func protectedEditCommit(
        grantID: String,
        contents: OwnedDescriptor,
        expectedVersion: FileVersion,
        confirmed: Bool = false
    ) async throws -> ProtectedEditCommitResponse {
        let request = ProtectedEditCommitRequest(
            grantID: grantID,
            contents: DescriptorSlot(index: 0),
            expectedVersion: expectedVersion,
            confirmed: confirmed
        )
        return try await send(request, descriptors: [contents])
    }
}

/// Bounded, READ-ONLY pagination of one Minis file. The app passes a read-only
/// descriptor, never a host path. Workers may not call this operation.
///
/// Readable roots (read-only, nothing is written, created, renamed or deleted):
///   * this chat's own workspace / attachments / offloads / browser;
///   * the app's global storage `/var/minis/shared`, `/var/minis/memory`,
///     `/var/minis/skills` and each active `/var/minis/mounts/<name>` — global
///     cross-session storage, never another chat's private data.
/// Refused by both ends: a symlink, a hard-linked file (nlink > 1), a FIFO, a
/// device, a directory, a hidden component, `..`, an absolute re-entry and any
/// path outside those roots. There is no arbitrary device path, no
/// `/dev/...`, no write and no delete; a read-only mounted folder is only read.
///
/// One call is one page: `length` is 1...262144 bytes (256 KiB) and the
/// allocation follows `length`, never the file size, so a 2 GiB file is paged
/// in place instead of being copied. `text` must be complete UTF-8; re-read the
/// same byte range with `base64` when it is not. `nextOffset` continues,
/// `eof` says when to stop, and a page is not a snapshot of the whole file.
/// The answer carries bytes and sizes only — never the host path, device or
/// inode.
public enum NativeFileReadEncoding: String, Codable, Sendable, Equatable {
    case text
    case base64
}

public struct NativeFileReadRequest: OperationRequest {
    public typealias Response = NativeFileReadResponse
    public static let operation = AppOperation.nativeFileRead
    public static let maximumLength = 256 * 1024
    public var input: DescriptorSlot
    public var offset: Int64
    public var length: Int
    public var encoding: NativeFileReadEncoding

    public init(input: DescriptorSlot = .init(index: 0), offset: Int64 = 0,
                length: Int = 64 * 1024, encoding: NativeFileReadEncoding = .text) {
        self.input = input; self.offset = offset; self.length = length; self.encoding = encoding
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        input = try c.decode(DescriptorSlot.self, forKey: .input)
        offset = try c.decodeIfPresent(Int64.self, forKey: .offset) ?? 0
        length = try c.decodeIfPresent(Int.self, forKey: .length) ?? 64 * 1024
        encoding = try c.decodeIfPresent(NativeFileReadEncoding.self, forKey: .encoding) ?? .text
    }
}

public struct NativeFileReadResponse: Codable, Sendable, Equatable {
    public var offset: Int64
    public var bytesRead: Int
    public var nextOffset: Int64
    public var size: Int64
    public var eof: Bool
    public var encoding: NativeFileReadEncoding
    /// Exactly one is present. Text is strict UTF-8; binary/partial code points
    /// must be read as base64, preserving the exact requested byte range.
    public var text: String?
    public var base64: String?

    public init(offset: Int64, bytesRead: Int, size: Int64, encoding: NativeFileReadEncoding,
                text: String? = nil, base64: String? = nil) {
        self.offset = offset; self.bytesRead = bytesRead; self.nextOffset = offset + Int64(bytesRead)
        self.size = size; self.eof = nextOffset >= size; self.encoding = encoding
        self.text = text; self.base64 = base64
    }
}

public extension ApelinService {
    func nativeFileRead(_ request: NativeFileReadRequest, input: OwnedDescriptor) async throws -> NativeFileReadResponse {
        try await send(request, descriptors: [input])
    }
}
