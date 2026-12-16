import ApelinCore
import ApelinProject
import ApelinProtocol
import Darwin
import Foundation

/// Runs only in the existing mobile environment worker. Nothing uploaded is
/// executed. A genuine empty workspace wraps Source/ without altering its bytes.
struct SourceArchiveImport {
    let descriptor: OwnedDescriptor
    let request: SourceArchiveImportRequest
    let layout: EnvironmentLayout
    let format: SourceArchiveFormat
    static let maximumBytes: Int64 = 512 << 20
    static let maximumEntries = 100_000

    init(_ request: SourceArchiveImportRequest, descriptors: [OwnedDescriptor], layout: EnvironmentLayout) throws {
        guard request.source.index == 0, descriptors.count == 1,
              !request.fileName.contains("\0"), !request.fileName.contains("/"),
              !request.fileName.contains("\\"),
              (request.targetProjectID != nil || ProjectName.validate(request.projectName) == nil) else {
            throw ApelinError(.badRequest, "sourceArchiveImport requires descriptor 0, a supported archive basename and a valid new project name")
        }
        format = try SourceArchiveFormat.named(request.fileName)
        let fd = descriptors[0]
        var info = stat()
        guard fstat(fd.rawValue, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_size > 0, info.st_size <= 2 << 30 else {
            throw ApelinError(.badRequest, "source archive must be a single-link regular file of at most 2 GiB")
        }
        descriptor = fd
        self.request = request
        self.layout = layout
    }

    func run(staging: URL, reporter: TaskReporter) throws -> JSONValue {
        reporter.stage("snapshottingSourceArchive")
        // Validate/extract the SAME private snapshot; the chat may still edit
        // its original attachment while an environment task is running.
        let snapshot = try snapshot(in: staging, reporter: reporter)
        reporter.stage("validatingSourceArchive")
        try format.validateMagic(snapshot.rawValue)
        if format == .zip {
            try SourceZIPDirectory.validate(snapshot.rawValue, maximumEntries: Self.maximumEntries, maximumBytes: Self.maximumBytes)
        } else {
            try SourceTARDirectory.validate(snapshot.rawValue, format: format, in: staging,
                                            maximumEntries: Self.maximumEntries, maximumBytes: Self.maximumBytes,
                                            reporter: reporter)
        }
        guard lseek(snapshot.rawValue, 0, SEEK_SET) == 0 else { throw ArchiveExtractor.posix("rewind validated source snapshot") }
        try reporter.checkCancelled()
        reporter.stage("extractingSource")
        let source = staging.appendingPathComponent("source", isDirectory: true)
        guard mkdir(source.path, 0o700) == 0 else { throw ArchiveExtractor.posix("make source staging") }
        let extractor = ArchiveExtractor(limits: .init(maximumBytes: Self.maximumBytes,
                                                      maximumEntries: Self.maximumEntries, maximumDepth: 64),
                                         sourceFormat: format)
        _ = try extractor.extract(.descriptor(snapshot.rawValue), into: source, reporter: reporter)
        // ArchiveExtractor never follows links while writing. TransferTree then
        // checks every relative link (including chains/cycles) inside this tree.
        // Count implicit parent directories too before the hashing traversal.
        var entries = 0
        var detected: [String] = []
        try inspect(source, relative: [], count: &entries, detected: &detected, reporter: reporter)
        guard entries > 0 else { throw ApelinError(.badRequest, "the source archive is empty") }
        _ = try TransferTree.collect(source, reporter: reporter)
        try reporter.checkCancelled()

        // A bound chat imports into its existing project. Validate and extract
        // fully before this branch; no template creation, identity replacement,
        // binding switch or merge-overwrite is involved.
        if let projectID = request.targetProjectID {
            return try placeInExistingProject(projectID, source: source, entries: entries,
                                              detected: detected, reporter: reporter)
        }

        // Reuse upstream identity creation in private staging, then publish the
        // whole completed workspace with an exclusive rename. No existing project
        // (including the caller's currently bound project) can be overwritten.
        let data = DataFolder(root: staging)
        let created = try ProjectStore(dataFolder: data).createEmpty(name: request.projectName)
        let workspace = URL(fileURLWithPath: created.path, isDirectory: true)
        let payload = workspace.appendingPathComponent("Source", isDirectory: true)
        guard renamex_np(source.path, payload.path, UInt32(RENAME_EXCL)) == 0 else {
            throw ArchiveExtractor.posix("place source inside the workspace")
        }
        try layout.data.makeLevels(to: layout.data.projects)
        guard let projects = CanonicalPath.resolve(layout.data.projects.path),
              let dataRoot = CanonicalPath.resolve(layout.data.root.path), projects == dataRoot + "/Projects" else {
            throw ApelinError(.denied, "Projects must be the canonical native data directory")
        }
        let destination = URL(fileURLWithPath: projects, isDirectory: true).appendingPathComponent(request.projectName)
        let result = JSONValue.object([
            "projectID": .string(created.projectID), "name": .string(created.name),
            "path": .string(destination.path), "sourceRoot": .string("Source"),
            "entries": .number(Double(entries)), "detectedFiles": .array(detected.sorted().map(JSONValue.string)),
            "buildState": .string("sourceImportedNeedsBuildConfiguration"),
            "missing": .array([
                .string("Workspace identity only; no build declaration was generated. Inspect Source/<path> and preserve its original manifest."),
                .string("Makefile/Theos and Package.swift are detected, not automatically supported. An explicit reviewed external declaration plus its native tools/SDK is required; Theos is not installed by import."),
                .string("After configuring a real build description, use projectCheck then buildStart and follow buildAttach to a terminal result.")
            ])
        ])
        try reporter.checkCancelled()
        reporter.stage("placingSource")
        guard renamex_np(workspace.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw ApelinError(.conflict, "A project named \(request.projectName) already exists; choose a new name. Nothing was overwritten.") }
            throw ArchiveExtractor.posix("publish source workspace")
        }
        // No throwing work after commit: the result names the committed identity.
        return result
    }

    private func placeInExistingProject(_ projectID: String, source: URL, entries: Int,
                                        detected: [String], reporter: TaskReporter) throws -> JSONValue {
        let store = ProjectStore(dataFolder: layout.data)
        let project = try store.root(of: projectID)
        guard let projects = CanonicalPath.resolve(layout.data.projects.path),
              let dataRoot = CanonicalPath.resolve(layout.data.root.path), projects == dataRoot + "/Projects",
              let canonical = CanonicalPath.resolve(project.root.path),
              canonical == projects + "/" + project.name else {
            throw ApelinError(.denied, "Current project must be a canonical directory inside Projects/")
        }
        let rootFD = open(project.root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { throw ArchiveExtractor.posix("open current project") }
        defer { close(rootFD) }
        // Re-read identity using the project's existing scoped reader, and bind
        // the opened directory to that path before the exclusive publication.
        var held = stat(), live = stat()
        guard fstat(rootFD, &held) == 0, lstat(project.root.path, &live) == 0,
              held.st_dev == live.st_dev, held.st_ino == live.st_ino,
              live.st_mode & S_IFMT == S_IFDIR else {
            throw ApelinError(.conflict, "Current project changed before source import")
        }
        let identity = try store.root(of: projectID)
        guard identity.root.path == project.root.path else {
            throw ApelinError(.conflict, "Current project identity changed before source import")
        }
        let result = JSONValue.object([
            "projectID": .string(projectID), "name": .string(project.name),
            "path": .string(project.root.path), "sourceRoot": .string("Source"),
            "entries": .number(Double(entries)), "detectedFiles": .array(detected.sorted().map(JSONValue.string)),
            "buildState": .string("sourceImportedNeedsBuildConfiguration"),
            "importedIntoExistingProject": .bool(true),
            "missing": .array([
                .string("Source imported into the CURRENT project. Preserve its ID, settings, Git and existing manifest; inspect Source/ and reuse its native build environment."),
                .string("Run projectCheck for this same projectID. If build configuration is missing, report it and configure only when requested; do not create another project.")
            ])
        ])
        try reporter.checkCancelled()
        reporter.stage("placingSourceInCurrentProject")
        guard renameatx_np(AT_FDCWD, source.path, rootFD, "Source", UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST || errno == ENOTEMPTY {
                throw ApelinError(.conflict, "当前项目已有 Source/；未覆盖任何文件，也未新建项目。请在当前项目中检查已有源码并明确合并／替换范围。")
            }
            throw ArchiveExtractor.posix("publish source into current project")
        }
        // Nothing may throw after commit. Existing apelin-project.json is intact.
        return result
    }

    private func snapshot(in staging: URL, reporter: TaskReporter) throws -> OwnedDescriptor {
        var before = stat()
        guard fstat(descriptor.rawValue, &before) == 0,
              before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1,
              before.st_size > 0, before.st_size <= 2 << 30 else {
            throw ApelinError(.badRequest, "source archive changed size before import")
        }
        let path = staging.appendingPathComponent("input.archive").path
        try reporter.checkCancelled()
        // fclonefileat clones the already-authorized inode directly. No
        // F_GETPATH/reopen race, and later edits to the original trigger COW.
        // The task-private staging directory owns this exclusive basename.
        var completed = false
        var created = false
        defer { if created && !completed { _ = unlink(path) } }
        let cloned: Bool
#if canImport(Darwin)
        cloned = fclonefileat(descriptor.rawValue, AT_FDCWD, path, 0) == 0
#else
        cloned = false
#endif
        if !cloned {
            // Only unavailable/cross-volume cloning may use the portable copy.
            // Other failures (including EEXIST) must never overwrite a path.
#if canImport(Darwin)
            let cloneError = errno
            guard cloneError == ENOTSUP || cloneError == EXDEV || cloneError == ENOSYS || cloneError == EINVAL else {
                throw ArchiveExtractor.posix("clone private archive snapshot")
            }
#endif
        }
        created = cloned
        let fd = cloned
            ? open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            : open(path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ArchiveExtractor.posix("create private archive snapshot") }
        created = true
        let owned = OwnedDescriptor(adopting: fd)
        var snapshotInfo = stat()
        guard fstat(fd, &snapshotInfo) == 0, snapshotInfo.st_mode & S_IFMT == S_IFREG,
              snapshotInfo.st_nlink == 1,
              !cloned || (snapshotInfo.st_size == before.st_size &&
                          (snapshotInfo.st_dev != before.st_dev || snapshotInfo.st_ino != before.st_ino)) else {
            throw ApelinError(.conflict, "private archive snapshot is invalid")
        }
        guard fchmod(fd, 0o600) == 0 else { throw ArchiveExtractor.posix("protect private archive snapshot") }
        if !cloned {
            var buffer = [UInt8](repeating: 0, count: 1 << 20)
            var total: Int64 = 0
            try buffer.withUnsafeMutableBytes { bytes in
                while total < Int64(before.st_size) {
                    try reporter.checkCancelled()
                    let amount = pread(descriptor.rawValue, bytes.baseAddress, min(bytes.count, Int(Int64(before.st_size) - total)), off_t(total))
                    if amount < 0 && errno == EINTR { continue }
                    guard amount > 0 else { throw ApelinError(.conflict, "source archive changed or could not be read") }
                    var written = 0
                    while written < amount {
                        let count = write(fd, bytes.baseAddress!.advanced(by: written), amount - written)
                        if count < 0 && errno == EINTR { continue }
                        guard count > 0 else { throw ArchiveExtractor.posix("write private archive snapshot") }
                        written += count
                    }
                    total += Int64(amount)
                }
            }
        }
        try reporter.checkCancelled()
        var after = stat()
        guard fstat(descriptor.rawValue, &after) == 0, before.st_size == after.st_size,
              before.st_dev == after.st_dev, before.st_ino == after.st_ino,
              before.st_mode == after.st_mode, before.st_nlink == after.st_nlink,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else {
            throw ApelinError(.conflict, "source archive changed during snapshot; nothing imported")
        }
        guard fstat(fd, &snapshotInfo) == 0, snapshotInfo.st_size == before.st_size else {
            throw ApelinError(.conflict, "private archive snapshot size is invalid")
        }
        guard lseek(fd, 0, SEEK_SET) == 0 else { throw ArchiveExtractor.posix("rewind private archive snapshot") }
        completed = true
        return owned
    }

    private func inspect(_ folder: URL, relative: [String], count: inout Int,
                         detected: inout [String], reporter: TaskReporter) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() {
            try reporter.checkCancelled()
            count += 1
            let parts = relative + [name]
            guard count <= Self.maximumEntries, parts.count <= 64 else {
                throw ApelinError(.badRequest, "source tree exceeds 100000 entries or depth 64 (including implicit folders)")
            }
            let url = folder.appendingPathComponent(name)
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw ArchiveExtractor.posix("inspect source entry") }
            if info.st_mode & S_IFMT == S_IFDIR {
                try inspect(url, relative: parts, count: &count, detected: &detected, reporter: reporter)
            } else if info.st_mode & S_IFMT == S_IFREG {
                guard info.st_nlink == 1 else { throw ApelinError(.badRequest, "source archive hard links are not supported") }
                if ["apelin-project.json", "Makefile", "makefile", "GNUmakefile", "Package.swift", "CMakeLists.txt", "package.json"].contains(name) {
                    guard detected.count < 1000 else { throw ApelinError(.badRequest, "too many build marker files") }
                    detected.append("Source/" + parts.joined(separator: "/"))
                }
            } else if info.st_mode & S_IFMT != S_IFLNK {
                throw ApelinError(.badRequest, "source archive contains a special file")
            }
        }
    }
}
