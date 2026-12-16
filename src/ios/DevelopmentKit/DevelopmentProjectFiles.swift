// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Darwin
import CryptoKit
import ApelinCore
import ApelinProtocol

/// No caller-supplied host root. The home/layout is the exact upstream
/// SessionHost/DataFolder layout, never NSHomeDirectory()/the app container.
/// All components BELOW the canonical mobile home are opened with openat +
/// O_NOFOLLOW. Open descriptors are checked again with F_GETPATH before I/O.
enum DevelopmentProjectFiles {
    static let maximumBytes = 1024 * 1024
    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK

    struct Scope {
        let descriptor: OwnedDescriptor
        let path: String
        let id: String
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func components(_ path: String, directory: Bool = false) throws -> [String] {
        if directory && path == "." { return [] }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !path.isEmpty, path.utf8.count <= 4096, parts.count <= 32,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0 != ".git" && !$0.contains("\0") && !$0.contains("\\") && $0.utf8.count <= 255 }) else {
            throw MinisDevFailure(code: "unsafe_path", message: "Use a plain project-relative path (no absolute path, empty component, dot, traversal, .git or NUL).")
        }
        return parts
    }

    private static func posix(_ action: String) -> MinisDevFailure {
        let code = errno
        return MinisDevFailure(code: "file_error", message: "\(action): \(String(cString: strerror(code)))", details: ["errno": code])
    }

    private static func directory(_ name: String, at parent: Int32) throws -> OwnedDescriptor {
        let fd = openat(parent, name, directoryFlags)
        guard fd >= 0 else { throw posix("Open directory \(name)") }
        return OwnedDescriptor(adopting: fd)
    }

    private static func verify(_ descriptor: Int32, inside root: String) throws {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { throw posix("Resolve opened descriptor") }
        let opened = String(cString: buffer)
        guard opened == root || opened.hasPrefix(root + "/") else {
            throw MinisDevFailure(code: "unsafe_path", message: "An opened project component moved outside its scope.")
        }
    }

    static func scope(name: String, projectID: String) throws -> Scope {
        guard ProjectName.validate(name) == nil, !name.contains("\0"), !projectID.isEmpty,
              DataFolder.bundleIdentifier == "com.zengniu.minis.devkit" else {
            throw MinisDevFailure(code: "unsafe_project", message: "Invalid project name/ID or engine namespace is not isolated.")
        }
        let home = RoothideRoot.mobileHome(for: Bundle.main.bundlePath)
        guard let resolved = realpath(home, nil) else { throw posix("Resolve mobile home") }
        defer { free(resolved) }
        let canonicalHome = String(cString: resolved)
        let raw = open(canonicalHome, directoryFlags)
        guard raw >= 0 else { throw posix("Open mobile home") }
        let homeFD = OwnedDescriptor(adopting: raw)
        let documents = try directory("Documents", at: homeFD.rawValue)
        let data = try directory(DataFolder.bundleIdentifier, at: documents.rawValue)
        let projects = try directory("Projects", at: data.rawValue)
        let project = try directory(name, at: projects.rawValue)
        let path = canonicalHome + "/Documents/" + DataFolder.bundleIdentifier + "/Projects/" + name
        try verify(project.rawValue, inside: path)
        let manifestFD = openat(project.rawValue, "apelin-project.json", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard manifestFD >= 0 else { throw posix("Open project identity") }
        let manifest = OwnedDescriptor(adopting: manifestFD)
        let json = try JSONSerialization.jsonObject(with: readBounded(manifest.rawValue, maximum: maximumBytes)) as? [String: Any]
        guard json?["projectID"] as? String == projectID else {
            throw MinisDevFailure(code: "project_identity_mismatch", message: "projectName and projectID do not identify the same existing project.")
        }
        return Scope(descriptor: project, path: path, id: projectID)
    }

    static func readBounded(_ fd: Int32, maximum: Int) throws -> Data {
        var metadata = stat()
        guard fstat(fd, &metadata) == 0 else { throw posix("Stat file") }
        guard metadata.st_mode & S_IFMT == S_IFREG, metadata.st_nlink == 1,
              metadata.st_size >= 0, metadata.st_size <= maximum else {
            throw MinisDevFailure(code: "unsafe_file", message: "File must be a single-link regular file no larger than \(maximum) bytes.")
        }
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 16384)
        while true {
            let count = Darwin.read(fd, &bytes, min(bytes.count, maximum + 1 - data.count))
            if count < 0 { if errno == EINTR { continue }; throw posix("Read file") }
            if count == 0 { return data }
            data.append(contentsOf: bytes.prefix(count))
            guard data.count <= maximum else { throw MinisDevFailure(code: "file_too_large", message: "File grew beyond the bounded read limit.") }
        }
    }

    private static func parent(_ parts: [String], scope: Scope, create: Bool) throws -> OwnedDescriptor {
        let copy = dup(scope.descriptor.rawValue)
        guard copy >= 0 else { throw posix("Duplicate project scope") }
        var current = OwnedDescriptor(adopting: copy)
        for component in parts {
            try verify(current.rawValue, inside: scope.path)
            if create && mkdirat(current.rawValue, component, 0o755) != 0 && errno != EEXIST {
                throw posix("Create project subdirectory")
            }
            current = try directory(component, at: current.rawValue)
        }
        try verify(current.rawValue, inside: scope.path)
        return current
    }

    static func read(path: String, scope: Scope) throws -> [String: Any] {
        let parts = try components(path)
        let parent = try parent(Array(parts.dropLast()), scope: scope, create: false)
        let raw = openat(parent.rawValue, parts.last!, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard raw >= 0 else { throw posix("Open project file") }
        let fd = OwnedDescriptor(adopting: raw)
        try verify(fd.rawValue, inside: scope.path)
        let data = try readBounded(fd.rawValue, maximum: maximumBytes)
        var result: [String: Any] = ["path": path, "bytes": data.count, "sha256": digest(data), "base64": data.base64EncodedString()]
        if let text = String(data: data, encoding: .utf8) { result["text"] = text }
        return result
    }

    static func write(path: String, data: Data, scope: Scope) throws -> [String: Any] {
        guard data.count <= maximumBytes else { throw MinisDevFailure(code: "file_too_large", message: "Project writes are limited to 1 MiB.") }
        let parts = try components(path)
        if path == "apelin-project.json" {
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard json?["projectID"] as? String == scope.id else {
                throw MinisDevFailure(code: "project_identity_mismatch", message: "A manifest edit must preserve the existing projectID.")
            }
        }
        let parent = try parent(Array(parts.dropLast()), scope: scope, create: true)
        let leaf = parts.last!
        var metadata = stat()
        if fstatat(parent.rawValue, leaf, &metadata, AT_SYMLINK_NOFOLLOW) == 0 {
            guard metadata.st_mode & S_IFMT == S_IFREG, metadata.st_nlink == 1 else {
                throw MinisDevFailure(code: "unsafe_file", message: "Cannot replace a link, directory or special file.")
            }
        } else if errno != ENOENT { throw posix("Inspect destination") }
        let temporary = ".minis-dev-" + UUID().uuidString.lowercased()
        let raw = openat(parent.rawValue, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o644)
        guard raw >= 0 else { throw posix("Create atomic write") }
        let fd = OwnedDescriptor(adopting: raw)
        defer { unlinkat(parent.rawValue, temporary, 0) }
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(fd.rawValue, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0 { if errno == EINTR { continue }; throw posix("Write project file") }
                guard count > 0 else { throw MinisDevFailure(code: "file_error", message: "Short write without progress.") }
                offset += count
            }
        }
        guard fsync(fd.rawValue) == 0 else { throw posix("Sync project file before commit") }
        try verify(parent.rawValue, inside: scope.path)
        guard renameat(parent.rawValue, temporary, parent.rawValue, leaf) == 0 else { throw posix("Commit project file") }
        return ["path": path, "bytes": data.count, "sha256": digest(data), "committed": true]
    }

    static func list(path: String, scope: Scope) throws -> [String: Any] {
        let parts = try components(path, directory: true)
        let folder = try parent(parts, scope: scope, create: false)
        let raw = dup(folder.rawValue)
        guard raw >= 0 else { throw posix("Duplicate listing scope") }
        guard let stream = fdopendir(raw) else { close(raw); throw posix("Open listing") }
        defer { closedir(stream) }
        var entries: [[String: Any]] = []
        var truncated = false
        while true {
            errno = 0
            guard let item = readdir(stream) else {
                if errno != 0 { throw posix("Read directory") }; break
            }
            let name = withUnsafeBytes(of: item.pointee.d_name) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            if name == "." || name == ".." || name == ".git" { continue }
            if entries.count == 500 { truncated = true; break }
            var metadata = stat()
            guard fstatat(folder.rawValue, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else { throw posix("Stat directory entry") }
            let kind = metadata.st_mode & S_IFMT
            entries.append(["name": name, "bytes": metadata.st_size,
                            "kind": kind == S_IFDIR ? "directory" : (kind == S_IFREG ? "file" : "blocked-link-or-special")])
        }
        try verify(folder.rawValue, inside: scope.path)
        return ["path": path, "entries": entries.sorted { ($0["name"] as? String ?? "") < ($1["name"] as? String ?? "") },
                "truncated": truncated, "limit": 500]
    }
}

// Adapted from the bundled Apelin ProjectEnvironmentEdit.swift; scanner and
// four-field verification retained. Existing file bytes outside bindings stay unchanged.

/// Rewrites the binding in `apelin-project.json` in place: the four strings
/// `environment.toolchain.id`, `.digest`, `environment.sdk.id` and `.digest`
/// are replaced, and every other byte stays as the user or the template
/// wrote it. The result is read back and must differ from the original in
/// those four values alone, or nothing is written. What is written is that
/// result in the manifest's written form (`ProjectManifestFormat`), which
/// reads back as the same document; one that does not read strictly is
/// written as the edit left it.
enum DevelopmentProjectEnvironmentEdit {
    static let fileName = "apelin-project.json"

    struct Result: Equatable {
        var data: Data
        /// `toolchain`, `sdk`: what the binding changed.
        var changed: [String]
    }

    static func rebind(_ data: Data, toolchain: ProjectComponentBinding, sdk: ProjectComponentBinding) throws -> Result {
        let wanted: [(path: String, value: String)] = [
            ("environment.toolchain.id", toolchain.id),
            ("environment.toolchain.digest", toolchain.digest),
            ("environment.sdk.id", sdk.id),
            ("environment.sdk.digest", sdk.digest),
        ]
        var scanner = Scanner(bytes: [UInt8](data), targets: Set(wanted.map(\.path)))
        try scanner.document()
        var bytes = [UInt8](data)
        var changed: Set<String> = []
        // From the end, so the earlier spans keep their offsets.
        let edits = try wanted.map { path, value -> (Range<Int>, [UInt8], String) in
            guard let found = scanner.strings[path] else {
                throw DevelopmentEnvironmentEditError("\(fileName) has no string \(path); fix its environment with file_edit first")
            }
            if found.value != value {
                changed.insert(String(path.split(separator: ".")[1]))
            }
            return try (found.span, encoded(value), found.value)
        }.sorted { $0.0.lowerBound > $1.0.lowerBound }
        for (span, replacement, _) in edits {
            bytes.replaceSubrange(span, with: replacement)
        }
        let result = Data(bytes)
        try verify(original: data, result: result, wanted: wanted)
        return Result(
            data: result,
            changed: ["toolchain", "sdk"].filter(changed.contains),
        )
    }

    private static func encoded(_ value: String) throws -> [UInt8] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try [UInt8](encoder.encode(value))
    }

    /// The result parses, holds the wanted values, and is the original in
    /// everything else.
    private static func verify(original: Data, result: Data, wanted: [(path: String, value: String)]) throws {
        guard var before = try JSONSerialization.jsonObject(with: original) as? [String: Any],
              var after = try JSONSerialization.jsonObject(with: result) as? [String: Any],
              let environment = after["environment"] as? [String: Any]
        else { throw DevelopmentEnvironmentEditError("\(fileName) did not read back as a JSON object") }
        for (path, value) in wanted {
            let parts = path.split(separator: ".").map(String.init)
            let member = environment[parts[1]] as? [String: Any]
            guard member?[parts[2]] as? String == value else {
                throw DevelopmentEnvironmentEditError("\(fileName) did not read back with \(path) set")
            }
        }
        guard var beforeEnvironment = before["environment"] as? [String: Any],
              var afterEnvironment = after["environment"] as? [String: Any]
        else { throw DevelopmentEnvironmentEditError("\(fileName) has no environment") }
        for key in ["toolchain", "sdk"] {
            var beforeMember = beforeEnvironment[key] as? [String: Any] ?? [:]
            var afterMember = afterEnvironment[key] as? [String: Any] ?? [:]
            for field in ["id", "digest"] {
                beforeMember[field] = nil
                afterMember[field] = nil
            }
            beforeEnvironment[key] = beforeMember
            afterEnvironment[key] = afterMember
        }
        before["environment"] = beforeEnvironment
        after["environment"] = afterEnvironment
        guard NSDictionary(dictionary: before).isEqual(to: after) else {
            throw DevelopmentEnvironmentEditError("rewriting \(fileName) would have changed more than its environment")
        }
    }

    /// A JSON reader that keeps where the strings at `targets` are, as byte
    /// ranges of their tokens. A target path that occurs twice is refused.
    private struct Scanner {
        let bytes: [UInt8]
        let targets: Set<String>
        var index = 0
        var strings: [String: (span: Range<Int>, value: String)] = [:]

        init(bytes: [UInt8], targets: Set<String>) {
            self.bytes = bytes
            self.targets = targets
        }

        mutating func document() throws {
            try value(path: "")
            skipWhitespace()
            guard index == bytes.count else { throw failure("text after the document") }
        }

        private func failure(_ what: String) -> DevelopmentEnvironmentEditError {
            DevelopmentEnvironmentEditError("\(DevelopmentProjectEnvironmentEdit.fileName) is not valid JSON (\(what) at byte \(index))")
        }

        private mutating func skipWhitespace() {
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) {
                index += 1
            }
        }

        private mutating func value(path: String) throws {
            skipWhitespace()
            guard index < bytes.count else { throw failure("an unfinished value") }
            switch bytes[index] {
            case UInt8(ascii: "{"):
                try object(path: path)
            case UInt8(ascii: "["):
                try array(path: path)
            case UInt8(ascii: "\""):
                let start = index
                let text = try string()
                if targets.contains(path) {
                    guard strings[path] == nil else { throw failure("\(path) twice") }
                    strings[path] = (start ..< index, text)
                }
            default:
                try scalar()
            }
        }

        private mutating func object(path: String) throws {
            index += 1
            skipWhitespace()
            if index < bytes.count, bytes[index] == UInt8(ascii: "}") {
                index += 1
                return
            }
            while true {
                skipWhitespace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw failure("a member name") }
                let key = try string()
                skipWhitespace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { throw failure("a colon") }
                index += 1
                try value(path: path.isEmpty ? key : path + "." + key)
                skipWhitespace()
                guard index < bytes.count else { throw failure("an unfinished object") }
                if bytes[index] == UInt8(ascii: ",") {
                    index += 1
                    continue
                }
                guard bytes[index] == UInt8(ascii: "}") else { throw failure("a comma or brace") }
                index += 1
                return
            }
        }

        private mutating func array(path: String) throws {
            index += 1
            skipWhitespace()
            if index < bytes.count, bytes[index] == UInt8(ascii: "]") {
                index += 1
                return
            }
            while true {
                try value(path: path + "[]")
                skipWhitespace()
                guard index < bytes.count else { throw failure("an unfinished array") }
                if bytes[index] == UInt8(ascii: ",") {
                    index += 1
                    continue
                }
                guard bytes[index] == UInt8(ascii: "]") else { throw failure("a comma or bracket") }
                index += 1
                return
            }
        }

        /// The string token at `index`, decoded; `index` ends past it.
        private mutating func string() throws -> String {
            let start = index
            index += 1
            while index < bytes.count, bytes[index] != UInt8(ascii: "\"") {
                index += bytes[index] == UInt8(ascii: "\\") ? 2 : 1
            }
            guard index < bytes.count else { throw failure("an unfinished string") }
            index += 1
            let token = Data(bytes[start ..< index])
            guard let text = try? JSONSerialization.jsonObject(with: token, options: .fragmentsAllowed) as? String else {
                throw failure("a bad string")
            }
            return text
        }

        private mutating func scalar() throws {
            let start = index
            while index < bytes.count, ![UInt8(ascii: ","), UInt8(ascii: "}"), UInt8(ascii: "]"), 0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) {
                index += 1
            }
            guard index > start else { throw failure("a value") }
        }
    }
}


private struct DevelopmentEnvironmentEditError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
