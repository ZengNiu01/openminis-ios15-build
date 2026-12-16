import FileProvider
import UniformTypeIdentifiers
import os.log
import CryptoKit

#if MINIS_LEGACY_FILE_PROVIDER
/// iOS 15 implementation of the enumerating File Provider API. Files are
/// materialized under documentStorageURL; App Group data stays authoritative.
final class FileProviderExtension: NSFileProviderExtension {
    static let topLevelSubdirs = ["memory", "skills", "shared"]
    static var providerRoot: URL {
        let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.zengniu.minis.app")!
        return group.appendingPathComponent("MinisFileProvider", isDirectory: true)
    }
    private let fileManager = FileManager.default
    private var manager: NSFileProviderManager {
        if let domain, let manager = NSFileProviderManager(for: domain) { return manager }
        return NSFileProviderManager.default
    }
    override init() {
        super.init()
        for name in Self.topLevelSubdirs {
            try? fileManager.createDirectory(at: Self.providerRoot.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let stamp = Bundle.main.executableURL.flatMap {
            (try? fileManager.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date
        }.map { ISO8601DateFormatter().string(from: $0) } ?? "?"
        FileProviderBootHealth.recordSuccessfulBoot(generation: stamp)
        FPSyncTraceLog.log("init legacy-ios15 domain=\(domain?.identifier.rawValue ?? "default") providerRoot=\(Self.providerRoot.path)")
    }
    // Store sync baselines outside the user-visible provider tree. The storage
    // URL includes the domain, so domains never share a materialization record.
    private struct MaterializationState: Codable {
        let digest: String
    }
    private func stateURL(for url: URL) throws -> URL {
        let group = Self.providerRoot.deletingLastPathComponent()
        let directory = group.appendingPathComponent("MinisConfig/FileProviderMaterializations", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let key = SHA256.hash(data: Data(url.standardizedFileURL.path.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(key + ".json")
    }
    private func digest(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    private func baseline(for url: URL) throws -> String? {
        let record = try stateURL(for: url)
        guard fileManager.fileExists(atPath: record.path) else { return nil }
        return try JSONDecoder().decode(MaterializationState.self, from: Data(contentsOf: record)).digest
    }
    private func recordBaseline(_ digest: String, for url: URL) throws {
        try JSONEncoder().encode(MaterializationState(digest: digest))
            .write(to: stateURL(for: url), options: .atomic)
    }
    private func coordinate(reading source: URL, writing target: URL,
                            accessor: (URL, URL) throws -> Void) throws {
        let coordinator = NSFileCoordinator()
        coordinator.purposeIdentifier = manager.providerIdentifier
        var coordinationError: NSError?
        var operationError: Error?
        coordinator.coordinate(readingItemAt: source, options: [], writingItemAt: target,
                               options: [], error: &coordinationError) { input, output in
            do { try accessor(input, output) } catch { operationError = error }
        }
        if let operationError { throw operationError }
        if let coordinationError { throw coordinationError }
    }
    /// Copy to a sibling first, then atomically publish it without loading a
    /// potentially large document into the extension's address space.
    private func publishCopy(from input: URL, to output: URL) throws {
        let staged = output.deletingLastPathComponent().appendingPathComponent(".minis-" + UUID().uuidString)
        defer { try? fileManager.removeItem(at: staged) }
        try fileManager.copyItem(at: input, to: staged)
        if fileManager.fileExists(atPath: output.path) {
            _ = try fileManager.replaceItemAt(output, withItemAt: staged)
        } else {
            try fileManager.moveItem(at: staged, to: output)
        }
    }
    private var conflict: Error {
        NSError(domain: NSCocoaErrorDomain, code: NSFileWriteFileExistsError,
                userInfo: [NSLocalizedDescriptionKey: "文件源与本地副本均已更改，已保留本地编辑，请处理冲突后重试。"])
    }
    private var missing: Error { NSFileProviderError(.noSuchItem) }
    private var denied: Error { NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError) }
    private func parts(_ identifier: NSFileProviderItemIdentifier) throws -> [String] {
        if identifier == .rootContainer { return [] }
        if #available(iOS 16.0, *), identifier == .trashContainer { throw missing }
        guard identifier != .workingSet else { throw missing }
        let raw = identifier.rawValue
        let values = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !values.isEmpty, Self.topLevelSubdirs.contains(values[0]),
              values.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") && !$0.contains("\0") }) else { throw missing }
        return values
    }
    private func checked(_ identifier: NSFileProviderItemIdentifier, under root: URL) throws -> URL {
        let components = try parts(identifier)
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let path = components.reduce(root) { $0.appendingPathComponent($1) }
        let resolved = path.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path == base.path || resolved.path.hasPrefix(base.path + "/") else { throw missing }
        return path
    }
    private func backing(_ identifier: NSFileProviderItemIdentifier) throws -> URL {
        try checked(identifier, under: Self.providerRoot)
    }
    private func identifier(forStorageURL url: URL) throws -> NSFileProviderItemIdentifier {
        let base = manager.documentStorageURL.standardizedFileURL
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(base.path + "/") else { throw missing }
        let identifier = NSFileProviderItemIdentifier(String(path.dropFirst(base.path.count + 1)))
        _ = try checked(identifier, under: base)
        return identifier
    }
    private func parent(of identifier: NSFileProviderItemIdentifier) -> NSFileProviderItemIdentifier {
        let path = (identifier.rawValue as NSString).deletingLastPathComponent
        return path.isEmpty ? .rootContainer : NSFileProviderItemIdentifier(path)
    }
    private func allowWrite(_ identifier: NSFileProviderItemIdentifier, container: Bool = false) throws {
        let values = try parts(identifier)
        guard values.first == "shared", container || values.count > 1 else { throw denied }
    }
    private func named(_ name: String, in parent: NSFileProviderItemIdentifier) throws -> NSFileProviderItemIdentifier {
        try allowWrite(parent, container: true)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
              !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
              !(name.hasPrefix("NSFileProvider") && name.hasSuffix("Identifier")) else { throw denied }
        return NSFileProviderItemIdentifier(parent.rawValue + "/" + name)
    }
    private func signal(_ identifier: NSFileProviderItemIdentifier) {
        manager.signalEnumerator(for: identifier) { _ in }
        manager.signalEnumerator(for: .workingSet) { _ in }
    }
    override func item(for identifier: NSFileProviderItemIdentifier) throws -> NSFileProviderItem {
        let url = try backing(identifier)
        guard fileManager.fileExists(atPath: url.path) else { throw missing }
        return FileProviderItem(url: url, parentIdentifier: parent(of: identifier), isRoot: identifier == .rootContainer)
    }
    override func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier) throws -> NSFileProviderEnumerator {
        if containerItemIdentifier == .workingSet { return FileProviderEnumerator(containerItemIdentifier: .rootContainer, recursive: true) }
        if #available(iOS 16.0, *), containerItemIdentifier == .trashContainer { return FileProviderEnumerator(containerItemIdentifier: .trashContainer) }
        _ = try backing(containerItemIdentifier)
        return FileProviderEnumerator(containerItemIdentifier: containerItemIdentifier)
    }
    override func urlForItem(withPersistentIdentifier identifier: NSFileProviderItemIdentifier) -> URL? {
        try? checked(identifier, under: manager.documentStorageURL)
    }
    override func persistentIdentifierForItem(at url: URL) -> NSFileProviderItemIdentifier? {
        try? identifier(forStorageURL: url)
    }
    override func providePlaceholder(at url: URL, completionHandler: @escaping (Error?) -> Void) {
        do {
            let identifier = try identifier(forStorageURL: url)
            let metadata = try item(for: identifier)
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try NSFileProviderManager.writePlaceholder(at: NSFileProviderManager.placeholderURL(for: url), withMetadata: metadata)
            completionHandler(nil)
        } catch { completionHandler(error) }
    }
    override func startProvidingItem(at url: URL, completionHandler: @escaping (Error?) -> Void) {
        do {
            let identifier = try identifier(forStorageURL: url)
            let source = try backing(identifier)
            guard fileManager.fileExists(atPath: source.path) else { throw missing }
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var isDirectory: ObjCBool = false
            fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory)
            if isDirectory.boolValue {
                try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
            } else {
                try coordinate(reading: source, writing: url) { input, output in
                    let sourceDigest = try self.digest(at: input)
                    if self.fileManager.fileExists(atPath: output.path) {
                        let localDigest = try self.digest(at: output)
                        if localDigest == sourceDigest {
                            try self.recordBaseline(sourceDigest, for: url)
                            return
                        }
                        // An unknown or edited cache is never overwritten.
                        guard let previous = try self.baseline(for: url), localDigest == previous else {
                            throw self.conflict
                        }
                    }
                    try self.publishCopy(from: input, to: output)
                    try self.recordBaseline(sourceDigest, for: url)
                }
            }
            completionHandler(nil)
        } catch { completionHandler(error) }
    }
    override func itemChanged(at url: URL) {
        do {
            let identifier = try identifier(forStorageURL: url)
            try allowWrite(identifier)
            let target = try backing(identifier)
            try coordinate(reading: url, writing: target) { input, output in
                var isDirectory: ObjCBool = false
                guard self.fileManager.fileExists(atPath: input.path, isDirectory: &isDirectory),
                      !isDirectory.boolValue else { throw self.denied }
                let localDigest = try self.digest(at: input)
                let exists = self.fileManager.fileExists(atPath: output.path)
                let sourceDigest = exists ? try self.digest(at: output) : nil
                if sourceDigest == localDigest {
                    try self.recordBaseline(localDigest, for: url)
                    return
                }
                guard let previous = try self.baseline(for: url), sourceDigest == previous else {
                    // Keep both versions, exposing the editor version as a new
                    // shared item rather than silently replacing the source.
                    let name = String(output.deletingPathExtension().lastPathComponent.prefix(48))
                        + "-conflict-" + localDigest
                    var recovery = output.deletingLastPathComponent().appendingPathComponent(name)
                    if !output.pathExtension.isEmpty { recovery.appendPathExtension(output.pathExtension) }
                    if self.fileManager.fileExists(atPath: recovery.path) {
                        guard try self.digest(at: recovery) == localDigest else { throw self.conflict }
                    } else {
                        try self.fileManager.copyItem(at: input, to: recovery)
                    }
                    throw self.conflict
                }
                try self.publishCopy(from: input, to: output)
                try self.recordBaseline(localDigest, for: url)
            }
            signal(parent(of: identifier))
        } catch {
            if let identifier = try? identifier(forStorageURL: url) { signal(parent(of: identifier)) }
            FPSyncTraceLog.log("legacy itemChanged failed; local edits retained: \(error.localizedDescription)")
        }
    }
    override func stopProvidingItem(at url: URL) {
        // Local-only provider: keep materialized edits; never evict App Group data.
    }
    override func importDocument(at fileURL: URL, toParentItemIdentifier parentItemIdentifier: NSFileProviderItemIdentifier,
                                 completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) {
        let access = fileURL.startAccessingSecurityScopedResource()
        defer { if access { fileURL.stopAccessingSecurityScopedResource() } }
        do {
            let identifier = try named(fileURL.lastPathComponent, in: parentItemIdentifier)
            let target = try backing(identifier)
            guard !fileManager.fileExists(atPath: target.path) else { throw CocoaError(.fileWriteFileExists) }
            try fileManager.copyItem(at: fileURL, to: target)
            completionHandler(try item(for: identifier), nil); signal(parentItemIdentifier)
        } catch { completionHandler(nil, error) }
    }
    override func createDirectory(withName directoryName: String, inParentItemIdentifier parentItemIdentifier: NSFileProviderItemIdentifier,
                                  completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) {
        do {
            let identifier = try named(directoryName, in: parentItemIdentifier)
            let url = try backing(identifier)
            guard !fileManager.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
            try fileManager.createDirectory(at: url, withIntermediateDirectories: false)
            completionHandler(try item(for: identifier), nil); signal(parentItemIdentifier)
        } catch { completionHandler(nil, error) }
    }
    override func renameItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, toName itemName: String,
                             completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) {
        reparentItem(withIdentifier: itemIdentifier, toParentItemWithIdentifier: parent(of: itemIdentifier), newName: itemName, completionHandler: completionHandler)
    }
    override func reparentItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier,
                               toParentItemWithIdentifier parentItemIdentifier: NSFileProviderItemIdentifier, newName: String?,
                               completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) {
        do {
            try allowWrite(itemIdentifier)
            let identifier = try named(newName ?? (itemIdentifier.rawValue as NSString).lastPathComponent, in: parentItemIdentifier)
            let source = try backing(itemIdentifier), target = try backing(identifier)
            guard identifier != itemIdentifier else { completionHandler(try item(for: itemIdentifier), nil); return }
            guard !fileManager.fileExists(atPath: target.path) else { throw CocoaError(.fileWriteFileExists) }
            try fileManager.moveItem(at: source, to: target)
            if let cached = urlForItem(withPersistentIdentifier: itemIdentifier) { try? fileManager.removeItem(at: cached) }
            completionHandler(try item(for: identifier), nil)
            signal(parent(of: itemIdentifier)); signal(parentItemIdentifier)
        } catch { completionHandler(nil, error) }
    }
    override func deleteItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, completionHandler: @escaping (Error?) -> Void) {
        do {
            try allowWrite(itemIdentifier)
            try fileManager.removeItem(at: backing(itemIdentifier))
            if let cached = urlForItem(withPersistentIdentifier: itemIdentifier) { try? fileManager.removeItem(at: cached) }
            completionHandler(nil); signal(parent(of: itemIdentifier))
        } catch { completionHandler(error) }
    }
}

#else
@available(iOS 16.0, *)
/// Replicated File Provider extension that exposes MinisFileProvider/ to the system Files app.
/// Structure: Minis → { memory, skills, shared }
/// Uses the modern NSFileProviderReplicatedExtension protocol (iOS 16+).
final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension {

    let domain: NSFileProviderDomain

    private static let log = OSLog(subsystem: "com.zengniu.minis.app.FileProvider", category: "Extension")

    /// Root directory for all FileProvider-visible files in the App Group container.
    static var providerRoot: URL {
        let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.zengniu.minis.app"
        )!
        let url = container.appendingPathComponent("MinisFileProvider", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The three top-level subdirectories exposed via the FileProvider.
    static let topLevelSubdirs = ["memory", "skills", "shared"]

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        super.init()
        let fm = FileManager.default
        let root = Self.providerRoot
        for sub in Self.topLevelSubdirs {
            try? fm.createDirectory(at: root.appendingPathComponent(sub, isDirectory: true),
                                    withIntermediateDirectories: true)
        }
        os_log("FileProviderExtension init — domain: %{public}@, providerRoot: %{public}@",
               log: Self.log, type: .info,
               domain.identifier.rawValue, root.path)

        let resolvedRoot = root.resolvingSymlinksInPath().path
        var rootSummaries: [String] = []
        for sub in Self.topLevelSubdirs {
            let dir = root.appendingPathComponent(sub, isDirectory: true)
            let count = (try? fm.contentsOfDirectory(atPath: dir.path).count) ?? -1
            rootSummaries.append("\(sub)=\(count)")
        }
        // [T-ios-fp-mac-bootcrash] Stamp every SUCCESSFUL launch with the app
        // version and the executable's mtime. The pre-main SIGILL launches
        // (TestFlight D8_ZguC2Ikr7Wl0fRI7Ubn, macOS 27 beta) can never log —
        // dyld dies before our code runs — so the diagnosis has to come from
        // the other side: the main app appends an "app-updated" line to this
        // same trace file when the bundle changes, and each init line here
        // carries the executable generation. If a .crash timestamp falls
        // between an "app-updated" line and the next init with a NEW exec
        // mtime, the bundle-replacement theory is confirmed from field data.
        let bundle = Bundle.main
        let ver = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        var execStamp = "?"
        if let execURL = bundle.executableURL,
           let mod = (try? fm.attributesOfItem(atPath: execURL.path))?[.modificationDate] as? Date {
            execStamp = ISO8601DateFormatter().string(from: mod)
        }
        let onMac = ProcessInfo.processInfo.isiOSAppOnMac
        FPSyncTraceLog.log("init domain=\(domain.identifier.rawValue) ver=\(ver)(\(build)) exec=\(execStamp) mac=\(onMac) providerRoot=\(root.path) resolved=\(resolvedRoot) [\(rootSummaries.joined(separator: " "))]")

        // [T-ios-fp-mac-bootcrash] Liveness heartbeat for the main app's
        // circuit breaker. Reaching this line means the appex bootstrapped —
        // dyld bound the entry stub and our code is running, which is exactly
        // what the pre-main SIGILL launches never achieve. The breaker in
        // MinisApp arms a pending marker when it registers the domain and
        // clears it when it sees this heartbeat; registrations that never get
        // one are what trip it. Written for the CURRENT executable generation
        // so a new build always starts from a clean slate.
        FileProviderBootHealth.recordSuccessfulBoot(generation: execStamp)

        Self.recoverFakeTrashDirIfNeeded(root: root)
        Self.cleanupLegacyLogsDirIfNeeded(root: root)
        Self.cleanupLegacyMountedFoldersIfNeeded(root: root)
    }

    /// Delete leftover FileProvider extension log directories.
    /// Two historical locations exist:
    ///   1. `<providerRoot>/logs/` — original buggy location (leaked
    ///      into iOS Files).
    ///   2. `<App Group>/MinisConfig/logs/` — second iteration; private
    ///      to the app, but still grew unbounded with one log file
    ///      written per FileProvider invocation.
    /// Both are now dead — the extension no longer writes any file
    /// logs (relies on `os_log` only), so we delete whatever is there.
    private static func cleanupLegacyLogsDirIfNeeded(root: URL) {
        let fm = FileManager.default

        // Location 1: under providerRoot (would leak into iOS Files).
        let inProvider = root.appendingPathComponent("logs", isDirectory: true)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: inProvider.path, isDirectory: &isDir), isDir.boolValue {
            try? fm.removeItem(at: inProvider)
        }

        // Location 2: under MinisConfig (private but still pure cruft).
        if let container = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.com.zengniu.minis.app") {
            let inConfig = container.appendingPathComponent("MinisConfig/logs", isDirectory: true)
            if fm.fileExists(atPath: inConfig.path, isDirectory: &isDir), isDir.boolValue {
                try? fm.removeItem(at: inConfig)
            }
        }
    }

    /// Delete a residual `mounted-folders.json` file that the main app
    /// already migrated to `MinisConfig/`. If both copies exist the main
    /// app prefers the current-location one and drops the legacy one,
    /// but if migration didn't run (e.g. extension launched first on a
    /// cold boot) we should still not expose the stale copy to Files.
    private static func cleanupLegacyMountedFoldersIfNeeded(root: URL) {
        let fm = FileManager.default
        let legacy = root.appendingPathComponent("mounted-folders.json")
        guard fm.fileExists(atPath: legacy.path) else { return }
        // Only delete if the canonical copy already exists under MinisConfig —
        // otherwise we'd lose the data.
        guard let container = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.com.zengniu.minis.app") else { return }
        let canonical = container.appendingPathComponent("MinisConfig/mounted-folders.json")
        if fm.fileExists(atPath: canonical.path) {
            try? fm.removeItem(at: legacy)
        }
    }

    /// Clean up any leftover `NSFileProviderTrashContainerItemIdentifier`
    /// directory under providerRoot. Historical bug: `createItem` /
    /// `modifyItem` would happily use this literal string as a path
    /// component when iOS Files tried to move an item to trash, creating
    /// a real directory whose name collides with the system-reserved
    /// identifier. The framework then gets confused and paused syncing.
    ///
    /// Contents are moved into `shared/_recovered_trash/` so no data is
    /// lost, and the fake directory is removed.
    private static func recoverFakeTrashDirIfNeeded(root: URL) {
        let fm = FileManager.default
        let fakeTrash = root.appendingPathComponent("NSFileProviderTrashContainerItemIdentifier", isDirectory: true)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: fakeTrash.path, isDirectory: &isDir), isDir.boolValue else {
            return
        }

        let recovered = root.appendingPathComponent("shared/_recovered_trash", isDirectory: true)
        do {
            try fm.createDirectory(at: recovered, withIntermediateDirectories: true)
        } catch {
            return
        }

        if let entries = try? fm.contentsOfDirectory(atPath: fakeTrash.path) {
            for name in entries {
                let src = fakeTrash.appendingPathComponent(name)
                var dst = recovered.appendingPathComponent(name)
                var n = 1
                while fm.fileExists(atPath: dst.path) {
                    let ext = (name as NSString).pathExtension
                    let base = (name as NSString).deletingPathExtension
                    let candidate = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
                    dst = recovered.appendingPathComponent(candidate)
                    n += 1
                }
                try? fm.moveItem(at: src, to: dst)
            }
        }

        try? fm.removeItem(at: fakeTrash)
    }

    func invalidate() {
        os_log("FileProviderExtension invalidate", log: Self.log, type: .info)
    }

    // MARK: - Signal helper

    /// Notify the system that a container's contents changed so it re-enumerates.
    private func signalParent(_ parentIdentifier: NSFileProviderItemIdentifier) {
        NSFileProviderManager(for: domain)?.signalEnumerator(for: parentIdentifier) { error in
            if let error {
                os_log("signalEnumerator(%{public}@) error: %{public}@",
                       log: Self.log, type: .error,
                       parentIdentifier.rawValue, error.localizedDescription)
            }
        }
    }

    // MARK: - Item Lookup

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        os_log("item(for: %{public}@)", log: Self.log, type: .debug, identifier.rawValue)
        if identifier == .rootContainer {
            completionHandler(FileProviderItem(url: Self.providerRoot, parentIdentifier: .rootContainer, isRoot: true), nil)
            return Progress()
        }
        if identifier == .trashContainer {
            completionHandler(nil, NSFileProviderError(.noSuchItem))
            return Progress()
        }
        let url = Self.providerRoot.appendingPathComponent(identifier.rawValue)
        guard FileManager.default.fileExists(atPath: url.path) else {
            completionHandler(nil, NSFileProviderError(.noSuchItem))
            return Progress()
        }
        let parentPath = (identifier.rawValue as NSString).deletingLastPathComponent
        let parentID = parentPath.isEmpty
            ? NSFileProviderItemIdentifier.rootContainer
            : NSFileProviderItemIdentifier(parentPath)
        completionHandler(FileProviderItem(url: url, parentIdentifier: parentID), nil)
        return Progress()
    }

    // MARK: - Enumeration

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier,
                    request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        os_log("enumerator(for: %{public}@)", log: Self.log, type: .info, containerItemIdentifier.rawValue)

        switch containerItemIdentifier {
        case .rootContainer:
            return FileProviderEnumerator(containerItemIdentifier: .rootContainer)
        case .workingSet:
            return FileProviderEnumerator(containerItemIdentifier: .rootContainer, recursive: true)
        case .trashContainer:
            return FileProviderEnumerator(containerItemIdentifier: .trashContainer)
        default:
            return FileProviderEnumerator(containerItemIdentifier: containerItemIdentifier)
        }
    }

    // MARK: - Fetch Contents

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier,
                       version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        let url = Self.providerRoot.appendingPathComponent(itemIdentifier.rawValue)
        guard FileManager.default.fileExists(atPath: url.path) else {
            completionHandler(nil, nil, NSFileProviderError(.noSuchItem))
            return Progress()
        }
        let parentPath = (itemIdentifier.rawValue as NSString).deletingLastPathComponent
        let parentID = parentPath.isEmpty
            ? NSFileProviderItemIdentifier.rootContainer
            : NSFileProviderItemIdentifier(parentPath)
        let item = FileProviderItem(url: url, parentIdentifier: parentID)

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let tempFile = tempDir.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.copyItem(at: url, to: tempFile)
            completionHandler(tempFile, item, nil)
        } catch {
            completionHandler(nil, nil, error)
        }
        return Progress()
    }

    // MARK: - Create Item

    func createItem(basedOn itemTemplate: NSFileProviderItem,
                    fields: NSFileProviderItemFields,
                    contents url: URL?,
                    options: NSFileProviderCreateItemOptions = [],
                    request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        // Block creation directly under root — only the fixed subdirs live there.
        // Block creation under memory/ or skills/ (read-only trees).
        // Block creation under trashContainer — we do not support a trash and
        // must not let iOS Files materialize a directory named after the
        // system-reserved identifier in providerRoot.
        let parentRaw = itemTemplate.parentItemIdentifier.rawValue
        if itemTemplate.parentItemIdentifier == .rootContainer
            || itemTemplate.parentItemIdentifier == .trashContainer
            || parentRaw == "memory" || parentRaw.hasPrefix("memory/")
            || parentRaw == "skills" || parentRaw.hasPrefix("skills/") {
            completionHandler(nil, [], false,
                              NSError(domain: NSCocoaErrorDomain,
                                      code: NSFileWriteNoPermissionError))
            return Progress()
        }

        let parentURL = Self.providerRoot.appendingPathComponent(itemTemplate.parentItemIdentifier.rawValue)
        let destURL = parentURL.appendingPathComponent(itemTemplate.filename)

        do {
            if itemTemplate.contentType == .folder {
                try FileManager.default.createDirectory(at: destURL, withIntermediateDirectories: true)
            } else if let sourceURL = url {
                if FileManager.default.fileExists(atPath: destURL.path) {
                    try FileManager.default.removeItem(at: destURL)
                }
                try FileManager.default.copyItem(at: sourceURL, to: destURL)
            }
            let item = FileProviderItem(url: destURL, parentIdentifier: itemTemplate.parentItemIdentifier)
            completionHandler(item, [], false, nil)
            signalParent(itemTemplate.parentItemIdentifier)
        } catch {
            completionHandler(nil, [], false, error)
        }
        return Progress()
    }

    // MARK: - Modify Item

    func modifyItem(_ item: NSFileProviderItem,
                    baseVersion version: NSFileProviderItemVersion,
                    changedFields: NSFileProviderItemFields,
                    contents newContents: URL?,
                    options: NSFileProviderModifyItemOptions = [],
                    request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let idRaw = item.itemIdentifier.rawValue

        // Block rename/move of the three fixed top-level subdirectories.
        if Self.topLevelSubdirs.contains(idRaw),
           changedFields.contains(.filename) || changedFields.contains(.parentItemIdentifier) {
            completionHandler(nil, [], false,
                              NSError(domain: NSCocoaErrorDomain,
                                      code: NSFileWriteNoPermissionError))
            return Progress()
        }

        // Block modifications to items under memory/ or skills/ (read-only).
        if idRaw.hasPrefix("memory/") || idRaw.hasPrefix("skills/") {
            completionHandler(nil, [], false,
                              NSError(domain: NSCocoaErrorDomain,
                                      code: NSFileWriteNoPermissionError))
            return Progress()
        }

        // Block moving items into the trash — we don't support a trash and
        // must not materialize a "NSFileProviderTrashContainerItemIdentifier"
        // directory in providerRoot. iOS Files will fall back to a hard
        // delete when it can't use the trash.
        if changedFields.contains(.parentItemIdentifier),
           item.parentItemIdentifier == .trashContainer {
            completionHandler(nil, [], false,
                              NSError(domain: NSCocoaErrorDomain,
                                      code: NSFileWriteNoPermissionError))
            return Progress()
        }

        let srcURL = Self.providerRoot.appendingPathComponent(item.itemIdentifier.rawValue)

        do {
            var destURL = srcURL
            if changedFields.contains(.filename) || changedFields.contains(.parentItemIdentifier) {
                let parentURL: URL
                if item.parentItemIdentifier == .rootContainer {
                    parentURL = Self.providerRoot
                } else {
                    parentURL = Self.providerRoot.appendingPathComponent(item.parentItemIdentifier.rawValue)
                }
                destURL = parentURL.appendingPathComponent(item.filename)
                if srcURL != destURL {
                    try FileManager.default.moveItem(at: srcURL, to: destURL)
                }
            }

            if changedFields.contains(.contents), let newContents {
                if FileManager.default.fileExists(atPath: destURL.path) {
                    try FileManager.default.removeItem(at: destURL)
                }
                try FileManager.default.copyItem(at: newContents, to: destURL)
            }

            let resultItem = FileProviderItem(url: destURL, parentIdentifier: item.parentItemIdentifier)
            completionHandler(resultItem, [], false, nil)
            signalParent(item.parentItemIdentifier)
        } catch {
            completionHandler(nil, [], false, error)
        }
        return Progress()
    }

    // MARK: - Delete Item

    func deleteItem(identifier: NSFileProviderItemIdentifier,
                    baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions = [],
                    request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        os_log("deleteItem id=%{public}@", log: Self.log, type: .info, identifier.rawValue)

        let idRaw = identifier.rawValue
        if Self.topLevelSubdirs.contains(idRaw)
            || idRaw.hasPrefix("memory/") || idRaw.hasPrefix("skills/") {
            completionHandler(NSError(domain: NSCocoaErrorDomain,
                                      code: NSFileWriteNoPermissionError))
            return Progress()
        }

        let url = Self.providerRoot.appendingPathComponent(identifier.rawValue)
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                os_log("deleteItem removeItem error: %{public}@",
                       log: Self.log, type: .error, error.localizedDescription)
                completionHandler(error)
                return Progress()
            }
        }

        // Derive parent identifier and signal it to re-enumerate.
        let parentPath = (identifier.rawValue as NSString).deletingLastPathComponent
        let parentID = parentPath.isEmpty
            ? NSFileProviderItemIdentifier.rootContainer
            : NSFileProviderItemIdentifier(parentPath)
        completionHandler(nil)
        signalParent(parentID)
        return Progress()
    }
}

#endif
