import ApelinCore
import ApelinProtocol
import ArchiveKit
import Darwin
import Foundation

/// The source endpoint is an allowlist, not libarchive's general format bidder.
/// Register exactly one container and (for TAR) one in-process compression filter.
public enum SourceArchiveFormat: String, Sendable, CaseIterable {
    case zip, tar, tarGzip, tarXZ, tarBzip2, tarZstd

    static func named(_ name: String) throws -> Self {
        guard !name.isEmpty, !name.contains("/"), !name.contains("\\"),
              !name.contains(":"), !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            throw ApelinError(.badRequest, "source archive requires a safe basename")
        }
        let lower = name.lowercased()
        let suffixes: [(String, Self)] = [
            (".tar.gz", .tarGzip), (".tgz", .tarGzip),
            (".tar.xz", .tarXZ), (".txz", .tarXZ),
            (".tar.bz2", .tarBzip2), (".tbz2", .tarBzip2),
            (".tar.zst", .tarZstd), (".tzst", .tarZstd),
            (".tar", .tar), (".zip", .zip),
        ]
        for (suffix, format) in suffixes where lower.hasSuffix(suffix) { return format }
        throw ApelinError(.badRequest, "Supported source archives: .zip, .tar, .tar.gz/.tgz, .tar.xz/.txz, .tar.bz2/.tbz2, .tar.zst/.tzst. Single compressed files, 7z, RAR and cpio are not supported.")
    }

    var filterCode: Int32 {
        switch self {
        case .zip, .tar: ARCHIVE_FILTER_NONE
        case .tarGzip: ARCHIVE_FILTER_GZIP
        case .tarXZ: ARCHIVE_FILTER_XZ
        case .tarBzip2: ARCHIVE_FILTER_BZIP2
        case .tarZstd: ARCHIVE_FILTER_ZSTD
        }
    }

    func register(_ archive: OpaquePointer, raw: Bool = false) throws {
        let filter: Int32 = switch self {
        case .zip, .tar: archive_read_support_filter_none(archive)
        case .tarGzip: archive_read_support_filter_gzip(archive)
        case .tarXZ: archive_read_support_filter_xz(archive)
        case .tarBzip2: archive_read_support_filter_bzip2(archive)
        case .tarZstd: archive_read_support_filter_zstd(archive)
        }
        // ARCHIVE_WARN can mean an external helper would be needed. Never use it.
        guard filter == ARCHIVE_OK else { throw ApelinError(.badRequest, "This native libarchive lacks the in-process \(rawValue) decoder") }
        let format = raw ? archive_read_support_format_raw(archive) :
            (self == .zip ? archive_read_support_format_zip(archive) : archive_read_support_format_tar(archive))
        guard format == ARCHIVE_OK else { throw ApelinError(.badRequest, "source archive container decoder unavailable") }
    }

    func validateDetected(_ archive: OpaquePointer, raw: Bool = false) throws {
        let expected: Int32 = raw ? ARCHIVE_FORMAT_RAW : (self == .zip ? ARCHIVE_FORMAT_ZIP : ARCHIVE_FORMAT_TAR)
        guard archive_format(archive) & ARCHIVE_FORMAT_BASE_MASK == expected,
              archive_filter_code(archive, 0) == filterCode,
              archive_filter_count(archive) == (filterCode == ARCHIVE_FILTER_NONE ? 1 : 2),
              archive_filter_code(archive, archive_filter_count(archive) - 1) == ARCHIVE_FILTER_NONE else {
            throw ApelinError(.badRequest, "source archive suffix, container and compression filter do not agree")
        }
    }

    /// pread never changes the descriptor position. Every later reader rewinds.
    func validateMagic(_ fd: Int32) throws {
        var bytes = [UInt8](repeating: 0, count: 8)
        let count = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) }
        guard count >= 4 else { throw ApelinError(.badRequest, "truncated source archive") }
        let matches: Bool = switch self {
        case .zip: Array(bytes.prefix(4)) == [0x50, 0x4b, 3, 4] || Array(bytes.prefix(4)) == [0x50, 0x4b, 5, 6]
        case .tar: true // Raw TAR checksum/structure is checked before extraction.
        case .tarGzip: Array(bytes.prefix(3)) == [0x1f, 0x8b, 8]
        case .tarXZ: Array(bytes.prefix(6)) == [0xfd, 0x37, 0x7a, 0x58, 0x5a, 0]
        case .tarBzip2: Array(bytes.prefix(3)) == [0x42, 0x5a, 0x68] && (0x31...0x39).contains(bytes[3])
        case .tarZstd: Array(bytes.prefix(4)) == [0x28, 0xb5, 0x2f, 0xfd]
        }
        guard matches else { throw ApelinError(.badRequest, "source archive compression/header does not match its suffix") }
    }
}
