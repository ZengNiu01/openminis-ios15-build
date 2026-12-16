import ApelinCore
import ApelinProtocol
import ArchiveKit
import Darwin
import Foundation
import zlib

/// Validate the entire decoded TAR before libarchive can hide extension headers
/// or stop at its first zero block. All data is private, bounded and rewound.
/// The extractor still independently checks every effective libarchive entry.
enum SourceTARDirectory {
    static func validate(_ fd: Int32, format: SourceArchiveFormat, in staging: URL,
                         maximumEntries: Int, maximumBytes: Int64,
                         reporter: TaskReporter) throws {
        let path = staging.appendingPathComponent("validated-input.tar").path
        let output = open(path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw ArchiveExtractor.posix("create private TAR validation snapshot") }
        defer { close(output); unlink(path) }
        // Headers + alignment + aggregate extension payloads have their own cap.
        let limit = maximumBytes + Int64(maximumEntries) * 1024 + (16 << 20)
        guard lseek(fd, 0, SEEK_SET) == 0 else { throw ArchiveExtractor.posix("rewind source TAR") }
        if format == .tarGzip {
            // libarchive's gzip filter does not verify CRC/ISIZE. zlib does,
            // including optional header CRC. Accept exactly one complete member.
            try decodeGzip(fd, into: output, limit: limit, reporter: reporter)
        } else {
            guard let archive = archive_read_new() else { throw bad("cannot create TAR validator") }
            defer { archive_read_free(archive) }
            try format.register(archive, raw: true)
            guard archive_read_open_fd(archive, fd, 1 << 20) == ARCHIVE_OK else { throw bad("cannot open compressed TAR") }
            var entry: OpaquePointer?
            guard archive_read_next_header(archive, &entry) == ARCHIVE_OK else { throw bad("missing TAR payload") }
            try format.validateDetected(archive, raw: true)
            var buffer = [UInt8](repeating: 0, count: 1 << 20)
            var total: Int64 = 0
            try buffer.withUnsafeMutableBytes { bytes in
                while true {
                    try reporter.checkCancelled()
                    let count = archive_read_data(archive, bytes.baseAddress, bytes.count)
                    guard count >= 0 else { throw bad("truncated or corrupt compressed TAR payload") }
                    if count == 0 { break }
                    total += Int64(count)
                    guard total <= limit else { throw bad("TAR payload including metadata exceeds its quota") }
                    try writeAll(output, bytes.baseAddress!, count)
                }
            }
            var inputInfo = stat()
            guard archive_read_next_header(archive, &entry) == ARCHIVE_EOF,
                  fstat(fd, &inputInfo) == 0,
                  archive_filter_bytes(archive, -1) == Int64(inputInfo.st_size),
                  archive_read_close(archive) == ARCHIVE_OK else { throw bad("incomplete compressed TAR stream or trailing compressed data") }
        }
        try validateBlocks(output, maximumEntries: maximumEntries, maximumBytes: maximumBytes, reporter: reporter)
        guard lseek(fd, 0, SEEK_SET) == 0 else { throw ArchiveExtractor.posix("rewind validated source archive") }
    }

    private static func decodeGzip(_ fd: Int32, into output: Int32, limit: Int64, reporter: TaskReporter) throws {
        var stream = z_stream()
        guard inflateInit2_(&stream, 15 + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw bad("gzip decoder unavailable") }
        defer { inflateEnd(&stream) }
        var input = [UInt8](repeating: 0, count: 1 << 20)
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        var total: Int64 = 0
        var ended = false
        while !ended {
            try reporter.checkCancelled()
            let count = input.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw bad("truncated gzip stream") }
            try input.withUnsafeMutableBytes { source in
                stream.next_in = source.baseAddress!.assumingMemoryBound(to: Bytef.self)
                stream.avail_in = uInt(count)
                repeat {
                    try reporter.checkCancelled()
                    let status = try buffer.withUnsafeMutableBytes { target -> Int32 in
                        stream.next_out = target.baseAddress!.assumingMemoryBound(to: Bytef.self)
                        stream.avail_out = uInt(target.count)
                        let result = inflate(&stream, Z_NO_FLUSH)
                        let produced = target.count - Int(stream.avail_out)
                        // A full output buffer can require one extra inflate
                        // call after input is exhausted. Refill on no progress.
                        if result == Z_BUF_ERROR && stream.avail_in == 0 && produced == 0 { return result }
                        guard result == Z_OK || result == Z_STREAM_END else { throw bad("gzip checksum, length or compressed data is invalid") }
                        total += Int64(produced)
                        guard total <= limit else { throw bad("TAR payload including metadata exceeds its quota") }
                        try writeAll(output, target.baseAddress!, produced)
                        return result
                    }
                    if status == Z_STREAM_END {
                        guard stream.avail_in == 0 else { throw bad("trailing data or concatenated gzip members are unsupported") }
                        ended = true
                        break
                    }
                } while stream.avail_in > 0 || stream.avail_out == 0
            }
        }
        var extra: UInt8 = 0
        var count: Int
        repeat { count = Darwin.read(fd, &extra, 1) } while count < 0 && errno == EINTR
        guard count == 0 else { throw bad("trailing data after gzip stream") }
    }

    private static func validateBlocks(_ fd: Int32, maximumEntries: Int, maximumBytes: Int64,
                                       reporter: TaskReporter) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size >= 1024, info.st_size % 512 == 0 else { throw bad("TAR is truncated or not block aligned") }
        let end = Int64(info.st_size)
        var offset: Int64 = 0
        var headers = 0
        var entries = 0
        var expanded: Int64 = 0
        var metadataBytes: Int64 = 0
        var pendingExtension = false
        while offset < end {
            try reporter.checkCancelled()
            let block = try read(fd, offset: offset, count: 512)
            if block.allSatisfy({ $0 == 0 }) {
                guard !pendingExtension, offset + 1024 <= end else { throw bad("dangling TAR metadata or missing second end block") }
                while offset < end {
                    try reporter.checkCancelled()
                    let bytes = try read(fd, offset: offset, count: Int(min(1 << 20, end - offset)))
                    guard bytes.allSatisfy({ $0 == 0 }) else { throw bad("nonzero data after TAR end marker") }
                    offset += Int64(bytes.count)
                }
                return
            }
            headers += 1
            guard headers <= maximumEntries * 4 + 32 else { throw bad("too many TAR metadata headers") }
            let checksum = try number(Array(block[148..<156]))
            let sum = block.enumerated().reduce(Int64(0)) { $0 + ((148..<156).contains($1.offset) ? 32 : Int64($1.element)) }
            guard checksum == sum else { throw bad("TAR header checksum mismatch") }
            let size = try number(Array(block[124..<136]))
            guard size <= maximumBytes else { throw bad("TAR entry exceeds expanded quota") }
            let padded = ((size + 511) / 512) * 512
            guard offset + 512 + padded <= end else { throw bad("truncated TAR entry payload") }
            let name = try string(Array(block[0..<100]))
            let link = try string(Array(block[157..<257]))
            let magic = Array(block[257..<263])
            guard magic == [117,115,116,97,114,0] || magic == [117,115,116,97,114,32] || magic.allSatisfy({ $0 == 0 }) else { throw bad("unsupported TAR header variant") }
            let prefix = magic == [117,115,116,97,114,0] ? try string(Array(block[345..<500])) : ""
            try safePath(prefix.isEmpty ? name : prefix + "/" + name)
            if !link.isEmpty { try safeLink(link) }
            let type = block[156]
            switch type {
            case 120, 103, 76, 75: // PAX local/global, GNU long name/link
                guard size > 0, size <= 1 << 20 else { throw bad("TAR extension payload exceeds 1 MiB") }
                metadataBytes += size
                guard metadataBytes <= 16 << 20 else { throw bad("TAR metadata exceeds 16 MiB") }
                let payload = try read(fd, offset: offset + 512, count: Int(size))
                if type == 120 || type == 103 {
                    try pax(payload, global: type == 103)
                } else {
                    guard payload.last == 0 else { throw bad("unterminated GNU long name") }
                    let value = try string(payload)
                    if type == 76 { try safePath(value) } else { try safeLink(value) }
                }
                if type != 103 { pendingExtension = true }
            case 0, 48, 53, 50: // regular file, directory, symlink
                pendingExtension = false
                entries += 1
                guard entries <= maximumEntries else { throw bad("too many TAR entries") }
                if type == 0 || type == 48 {
                    expanded += size
                    guard expanded <= maximumBytes else { throw bad("TAR exceeds expanded quota") }
                } else {
                    guard size == 0 else { throw bad("directory/link TAR payload must be empty") }
                }
            default: throw bad("TAR hard links, sparse files, devices and unknown entry types are unsupported")
            }
            // Read every payload, including extension and padding, rather than
            // trusting a seek over data which may not actually exist.
            var cursor = offset + 512
            while cursor < offset + 512 + padded {
                try reporter.checkCancelled()
                let count = Int(min(1 << 20, offset + 512 + padded - cursor))
                _ = try read(fd, offset: cursor, count: count)
                cursor += Int64(count)
            }
            offset += 512 + padded
        }
        throw bad("TAR has no two-block end marker")
    }

    private static func pax(_ bytes: [UInt8], global: Bool) throws {
        var offset = 0
        var keys = Set<String>()
        while offset < bytes.count {
            guard let space = bytes[offset...].firstIndex(of: 32), space > offset,
                  bytes[offset..<space].allSatisfy({ (48...57).contains($0) }),
                  let count = Int(String(decoding: bytes[offset..<space], as: UTF8.self)),
                  count > space - offset + 3, count <= bytes.count - offset,
                  bytes[offset + count - 1] == 10 else { throw bad("malformed PAX record length") }
            let record = Array(bytes[(space + 1)..<(offset + count - 1)])
            guard let equal = record.firstIndex(of: 61), equal > 0,
                  let key = String(bytes: record[..<equal], encoding: .utf8),
                  let value = String(bytes: record[(equal + 1)...], encoding: .utf8),
                  !record.contains(0), keys.insert(key).inserted else { throw bad("invalid or duplicate PAX key") }
            switch key {
            case "path":
                guard !global else { throw bad("global PAX path overrides are unsupported") }
                try safePath(value)
            case "linkpath":
                guard !global else { throw bad("global PAX link overrides are unsupported") }
                try safeLink(value)
            case "size":
                // Overrides change physical payload boundaries. Refuse instead
                // of validating one size while libarchive reads another.
                throw bad("PAX size overrides and sparse archives are unsupported")
            case "mtime", "atime", "ctime", "uid", "gid", "uname", "gname", "comment", "charset", "hdrcharset":
                guard !value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { throw bad("control character in PAX metadata") }
            default:
                // Unknown vendor metadata could alter paths, types or size.
                throw bad("unsupported PAX metadata key: \(key)")
            }
            offset += count
        }
    }

    private static func safePath(_ name: String) throws {
        guard !name.contains("\\"), !name.contains(":"),
              !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { throw bad("unsafe raw TAR path") }
        _ = try ArchiveExtractor.components(of: name, maximumDepth: 64)
    }

    private static func safeLink(_ name: String) throws {
        guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\"), !name.contains(":"),
              !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { throw bad("unsafe raw TAR link") }
        // Relative ../ is checked against the final source tree, including chains.
    }

    private static func string(_ bytes: [UInt8]) throws -> String {
        let end = bytes.firstIndex(of: 0) ?? bytes.count
        guard bytes[end...].allSatisfy({ $0 == 0 }),
              let value = String(bytes: bytes[..<end], encoding: .utf8) else { throw bad("TAR name is not UTF-8 or contains embedded NUL data") }
        return value
    }

    private static func number(_ bytes: [UInt8]) throws -> Int64 {
        // Ordinary octal and nonnegative GNU base-256 numbers, with overflow checks.
        if bytes[0] & 0x80 != 0 {
            guard bytes[0] & 0x40 == 0 else { throw bad("negative TAR size") }
            var value = Int64(bytes[0] & 0x3f)
            for byte in bytes.dropFirst() {
                guard value <= (Int64.max - Int64(byte)) / 256 else { throw bad("TAR numeric overflow") }
                value = value * 256 + Int64(byte)
            }
            return value
        }
        let digits = bytes.drop(while: { $0 == 0 || $0 == 32 }).prefix(while: { $0 != 0 && $0 != 32 })
        guard digits.allSatisfy({ (48...55).contains($0) }) else { throw bad("invalid TAR octal field") }
        let suffix = bytes.dropFirst(bytes.distance(from: bytes.startIndex, to: digits.endIndex))
        guard suffix.allSatisfy({ $0 == 0 || $0 == 32 }) else { throw bad("ambiguous TAR numeric field") }
        var value: Int64 = 0
        for digit in digits {
            guard value <= (Int64.max - Int64(digit - 48)) / 8 else { throw bad("TAR numeric overflow") }
            value = value * 8 + Int64(digit - 48)
        }
        return value
    }

    private static func read(_ fd: Int32, offset: Int64, count: Int) throws -> [UInt8] {
        var result = [UInt8](repeating: 0, count: count)
        try result.withUnsafeMutableBytes { bytes in
            var done = 0
            while done < count {
                let amount = pread(fd, bytes.baseAddress!.advanced(by: done), count - done, off_t(offset + Int64(done)))
                if amount < 0 && errno == EINTR { continue }
                guard amount > 0 else { throw bad("truncated TAR payload") }
                done += amount
            }
        }
        return result
    }

    private static func writeAll(_ fd: Int32, _ bytes: UnsafeRawPointer, _ count: Int) throws {
        var done = 0
        while done < count {
            let amount = Darwin.write(fd, bytes.advanced(by: done), count - done)
            if amount < 0 && errno == EINTR { continue }
            guard amount > 0 else { throw ArchiveExtractor.posix("write decoded TAR snapshot") }
            done += amount
        }
    }

    private static func bad(_ message: String) -> ApelinError { ApelinError(.badRequest, message) }
}
