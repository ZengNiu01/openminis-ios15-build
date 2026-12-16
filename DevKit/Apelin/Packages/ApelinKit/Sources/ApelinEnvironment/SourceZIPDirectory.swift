import ApelinProtocol
import Darwin
import Foundation

/// Raw ZIP directory validation precedes libarchive's C-string path API: a
/// malicious embedded NUL must not be silently truncated. ZIP64, split disks,
/// encrypted archives and prepended executables are explicitly unsupported by
/// source import; SDK/transfer readers retain their own format support.
enum SourceZIPDirectory {
    static func validate(_ fd: Int32, maximumEntries: Int, maximumBytes: Int64) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size >= 22 else { throw bad("not a ZIP directory") }
        let size = Int64(info.st_size)
        let tailSize = Int(min(size, 22 + 65535))
        let tail = try bytes(fd, offset: size - Int64(tailSize), count: tailSize)
        var end: Int?
        for index in stride(from: tail.count - 22, through: 0, by: -1) {
            if u32(tail, index) == 0x06054b50, index + 22 + Int(u16(tail, index + 20)) == tail.count { end = index; break }
        }
        guard let end else { throw bad("missing ZIP end record") }
        let count = Int(u16(tail, end + 10))
        let directorySize = Int64(u32(tail, end + 12))
        let directoryOffset = Int64(u32(tail, end + 16))
        guard u16(tail, end + 4) == 0, u16(tail, end + 6) == 0,
              Int(u16(tail, end + 8)) == count, count > 0, count < 65535,
              count <= maximumEntries, directorySize != 0xffffffff, directoryOffset != 0xffffffff,
              directorySize <= 32 << 20,
              directoryOffset + directorySize == size - Int64(tailSize) + Int64(end) else {
            throw bad("ZIP64, empty, split or oversized ZIP directory is unsupported")
        }
        let directory = try bytes(fd, offset: directoryOffset, count: Int(directorySize))
        var cursor = 0
        var expanded: Int64 = 0
        var seen = Set<String>()
        var ranges: [(Int64, Int64)] = []
        for _ in 0..<count {
            guard cursor + 46 <= directory.count, u32(directory, cursor) == 0x02014b50 else { throw bad("bad ZIP central record") }
            let flags = u16(directory, cursor + 8)
            let method = u16(directory, cursor + 10)
            let packed = Int64(u32(directory, cursor + 20))
            let unpacked = Int64(u32(directory, cursor + 24))
            let nameSize = Int(u16(directory, cursor + 28))
            let extraSize = Int(u16(directory, cursor + 30))
            let commentSize = Int(u16(directory, cursor + 32))
            let offset = Int64(u32(directory, cursor + 42))
            let next = cursor + 46 + nameSize + extraSize + commentSize
            guard next <= directory.count, nameSize > 0, nameSize <= 4096,
                  flags & 1 == 0, [UInt16(0), UInt16(8)].contains(method),
                  u16(directory, cursor + 34) == 0, packed != 0xffffffff, unpacked != 0xffffffff,
                  offset != 0xffffffff, expanded + unpacked <= maximumBytes else {
                throw bad("encrypted/unsupported ZIP entry, ZIP64 or expanded size limit")
            }
            let name = Array(directory[(cursor + 46)..<(cursor + 46 + nameSize)])
            guard let text = String(bytes: name, encoding: .utf8), !name.contains(0),
                  !text.contains("\\"), !text.contains(":"),
                  !text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { throw bad("ZIP names must be unambiguous UTF-8 without NUL") }
            let components = try ArchiveExtractor.components(of: text, maximumDepth: 64)
            let entryMode = (u32(directory, cursor + 38) >> 16) & 0xf000
            guard (!components.isEmpty || (entryMode == 0x4000 && unpacked == 0)),
                  seen.insert(components.joined(separator: "/")).inserted else { throw bad("empty non-directory or duplicate ZIP path") }
            if entryMode == 0x4000 { guard unpacked == 0 else { throw bad("ZIP directory has a payload") } }
            try checkExtras(Array(directory[(cursor + 46 + nameSize)..<(cursor + 46 + nameSize + extraSize)]))
            let local = try bytes(fd, offset: offset, count: 30)
            guard u32(local, 0) == 0x04034b50, u16(local, 6) == flags, u16(local, 8) == method,
                  Int(u16(local, 26)) == nameSize else { throw bad("ZIP local/central header mismatch") }
            guard try bytes(fd, offset: offset + 30, count: nameSize) == name else { throw bad("ZIP local/central names differ") }
            let localExtraSize = Int(u16(local, 28))
            try checkExtras(bytes(fd, offset: offset + 30 + Int64(nameSize), count: localExtraSize))
            let dataOffset = offset + 30 + Int64(nameSize) + Int64(localExtraSize)
            let dataEnd = dataOffset + packed
            guard dataEnd <= directoryOffset else { throw bad("ZIP entry overlaps directory") }
            let mode = (u32(directory, cursor + 38) >> 16) & 0xf000
            guard mode == 0 || mode == 0x8000 || mode == 0x4000 || mode == 0xa000 else { throw bad("ZIP has a special file") }
            if mode == 0xa000 {
                // libarchive's own ZIP writer uses stored bytes for links. Reject
                // compressed link payloads explicitly instead of reading an
                // unbounded link through its C-string accessor.
                guard method == 0, packed == unpacked, unpacked > 0, unpacked <= 4096 else { throw bad("source ZIP links must be stored, nonempty and at most 4096 bytes") }
                let target = try bytes(fd, offset: dataOffset, count: Int(unpacked))
                guard let text = String(bytes: target, encoding: .utf8), !target.contains(0),
                      !text.hasPrefix("/"), !text.contains("\\"), !text.contains(":"),
                      !text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { throw bad("unsafe ZIP link bytes") }
            }
            var recordEnd = dataEnd
            if flags & 8 != 0 {
                let first = try bytes(fd, offset: dataEnd, count: 4)
                let signatureBytes = u32(first, 0) == 0x08074b50 ? 4 : 0
                let descriptor = try bytes(fd, offset: dataEnd + Int64(signatureBytes), count: 12)
                guard u32(descriptor, 0) == u32(directory, cursor + 16),
                      Int64(u32(descriptor, 4)) == packed, Int64(u32(descriptor, 8)) == unpacked else {
                    throw bad("ZIP data descriptor differs from central directory")
                }
                recordEnd += Int64(signatureBytes + 12)
            } else {
                guard u32(local, 14) == u32(directory, cursor + 16),
                      Int64(u32(local, 18)) == packed, Int64(u32(local, 22)) == unpacked else {
                    throw bad("ZIP local/central sizes or CRC differ")
                }
            }
            guard recordEnd <= directoryOffset else { throw bad("ZIP descriptor overlaps directory") }
            ranges.append((offset, recordEnd))
            expanded += unpacked
            cursor = next
        }
        guard cursor == directory.count else { throw bad("unlisted ZIP directory records") }
        ranges.sort { $0.0 < $1.0 }
        guard ranges.first?.0 == 0 else { throw bad("prepended ZIP data is unsupported") }
        for index in ranges.indices.dropFirst() {
            guard ranges[index].0 == ranges[index - 1].1 else {
                throw bad("overlapping ZIP entries or unlisted data between members")
            }
        }
        guard ranges.last?.1 == directoryOffset else { throw bad("unlisted ZIP data before directory") }
    }

    private static func checkExtras(_ bytes: [UInt8]) throws {
        var cursor = 0
        while cursor < bytes.count {
            guard cursor + 4 <= bytes.count else { throw bad("truncated ZIP extra field") }
            let kind = u16(bytes, cursor)
            let count = Int(u16(bytes, cursor + 2))
            guard cursor + 4 + count <= bytes.count else { throw bad("truncated ZIP extra value") }
            // Unicode path overrides, Unix alternate links and ZIP64 could
            // change the names/types checked above. Support the ordinary time,
            // uid/gid and timestamp extensions emitted by common ZIP writers.
            guard [UInt16(0x5455), 0x7875, 0x000a, 0x5855].contains(kind) else {
                throw bad("unsupported ZIP extra field; re-export ordinary UTF-8 ZIP without path overrides/ZIP64")
            }
            cursor += 4 + count
        }
    }

    private static func bytes(_ fd: Int32, offset: Int64, count: Int) throws -> [UInt8] {
        guard offset >= 0, count >= 0 else { throw bad("bad ZIP range") }
        var result = [UInt8](repeating: 0, count: count)
        try result.withUnsafeMutableBytes { buffer in
            var done = 0
            while done < count {
                let amount = pread(fd, buffer.baseAddress!.advanced(by: done), count - done, off_t(offset + Int64(done)))
                if amount < 0 && errno == EINTR { continue }
                guard amount > 0 else { throw bad("truncated ZIP metadata") }
                done += amount
            }
        }
        return result
    }
    private static func u16(_ b: [UInt8], _ p: Int) -> UInt16 { UInt16(b[p]) | UInt16(b[p + 1]) << 8 }
    private static func u32(_ b: [UInt8], _ p: Int) -> UInt32 { UInt32(u16(b, p)) | UInt32(u16(b, p + 2)) << 16 }
    private static func bad(_ text: String) -> ApelinError { ApelinError(.badRequest, text) }
}
