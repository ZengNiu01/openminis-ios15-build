import Foundation

/// Reads and writes PendingShare data to the App Group shared container.
/// Compiled into both the main app target and the Share Extension target.
enum SharedContainerStore {
    static let appGroupID = "group.com.zengniu.minis.app"

    private static let pendingShareKey = "pendingShare"
    private static let importLock = NSLock()
    private static var importingFiles: [String: Set<UUID>] = [:]

    /// A placeholder is not a copied attachment. Keep shared sources alive
    /// through asynchronous import (and retry); never retain arbitrary URLs.
    static func retainForImport(_ url: URL, owner: UUID) {
        guard let dir = sharedFileDirectory,
              url.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL else { return }
        importLock.lock(); defer { importLock.unlock() }
        importingFiles[url.standardizedFileURL.path, default: []].insert(owner)
    }

    static func releaseAfterImport(_ url: URL, owner: UUID) {
        let path = url.standardizedFileURL.path
        importLock.lock(); defer { importLock.unlock() }
        guard var owners = importingFiles[path] else { return }
        owners.remove(owner)
        if owners.isEmpty {
            importingFiles.removeValue(forKey: path)
            try? FileManager.default.removeItem(at: url)
        } else {
            importingFiles[path] = owners
        }
    }

    static var sharedDefaults: UserDefaults? {
        UserDefaults(suiteName: appGroupID)
    }

    /// Directory in the shared container for transferring attachment files.
    static var sharedFileDirectory: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent("ShareExtension", isDirectory: true)
    }

    // MARK: - Write (called by Share Extension)

    static func savePendingShare(_ share: PendingShare) {
        guard let defaults = sharedDefaults else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(share) {
            defaults.set(data, forKey: pendingShareKey)
            defaults.synchronize()
        }
    }

    // MARK: - Read & Consume (called by main app)

    static func loadPendingShare() -> PendingShare? {
        guard let defaults = sharedDefaults,
              let data = defaults.data(forKey: pendingShareKey) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PendingShare.self, from: data)
    }

    static func clearPendingShare() {
        sharedDefaults?.removeObject(forKey: pendingShareKey)
        sharedDefaults?.synchronize()
    }

    /// Remove transfer files, excluding sources owned by an async import or
    /// an unconsumed pending share. A newer share must not be wiped by an older one.
    static func cleanSharedFiles() {
        guard let dir = sharedFileDirectory else { return }
        let pendingNames = Set((loadPendingShare()?.items ?? [])
            .filter { $0.kind == .attachment }.map(\.value))
        let fm = FileManager.default
        importLock.lock(); defer { importLock.unlock() }
        if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for file in files where importingFiles[file.standardizedFileURL.path] == nil
                && !pendingNames.contains(file.lastPathComponent) {
                try? fm.removeItem(at: file)
            }
        }
    }
}
