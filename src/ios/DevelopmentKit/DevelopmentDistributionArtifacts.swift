// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CryptoKit
import Darwin
import ApelinCore
import ApelinProtocol

struct DevelopmentDistributionPackage: Identifiable, Sendable {
    let artifactID: String
    let bootstrap: String
    let packageID: String
    let version: String
    let path: String
    let digest: String
    var published = false
    var id: String { artifactID }
}

/// Upstream has no artifact-list wire operation. Read ONLY its bounded native records,
/// verify canonical Builds scope and rehash before selection and before sharing/publishing.
enum DevelopmentDistributionArtifacts {
    struct Snapshot: Sendable {
        var projectID: String
        var title: String
        var blocker: String?
        var packages: [DevelopmentDistributionPackage]
    }
    private struct Record: Decodable {
        let artifactID: String
        let projectID: String
        let configuration: String
        let bootstrap: String
        let path: String
        let digest: String
        let packageID: String
        let packageVersion: String
        let architecture: String
        let createdAt: Date
    }
    static func snapshot(projectID: String, repository: DistributionRepository?) throws -> Snapshot {
        let folder = DataFolder.app
        guard let projects = CanonicalPath.resolve(folder.projects.path) else { throw CocoaError(.fileReadNoSuchFile) }
        let names = try FileManager.default.contentsOfDirectory(atPath: projects)
        var project: JSONValue?
        var folderName = ""
        for name in names {
            guard let path = folder.project(named: name), let root = CanonicalPath.resolve(path.path), root == projects + "/" + name,
                  let manifest = CanonicalPath.resolve(root + "/apelin-project.json"), manifest == root + "/apelin-project.json",
                  let data = bounded(manifest), let value = try? JSONCoding.decode(JSONValue.self, from: data),
                  let id = value["projectID"]?.stringValue, id == projectID || name == projectID else { continue }
            project = value; folderName = name; break
        }
        guard let manifest = project, let id = manifest["projectID"]?.stringValue else { throw CocoaError(.fileReadNoSuchFile) }
        let workspace = manifest["kind"]?.stringValue == "workspace" || manifest["buildSystem"]?.stringValue == "external"
        let blocker: String?
        if workspace { blocker = manifest["external"]?["script"]?.stringValue?.isEmpty == false ? nil : "工作区尚未声明构建脚本。请先添加写出 .deb 的 external.script。" }
        else if case .object? = manifest["build"] { blocker = nil }
        else { blocker = "项目尚无构建描述。" }
        let packageID = manifest["package"]?["id"]?.stringValue
        let version = manifest["package"]?["version"]?.stringValue
        let recordsRoot = folder.root.appendingPathComponent("Builds/artifacts").path
        if let resolvedRecords = CanonicalPath.resolve(recordsRoot) {
            guard let canonicalRoot = CanonicalPath.resolve(folder.root.path), resolvedRecords == canonicalRoot + "/Builds/artifacts" else {
                throw ApelinError(.denied, "拒绝读取越出开发数据目录的产物记录。")
            }
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: recordsRoot)) ?? []
        let records: [Record] = files.filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.compactMap { name in
            guard let data = bounded(recordsRoot + "/" + name), let item = try? JSONCoding.decode(Record.self, from: data),
                  item.projectID == id, item.configuration == "Release",
                  workspace || (item.packageID == packageID && item.packageVersion == version) else { return nil }
            return item
        }
        var result: [DevelopmentDistributionPackage] = []
        for target in ["roothide", "rootless"] {
            let ofTarget = records.filter { $0.bootstrap == target }.sorted { $0.createdAt > $1.createdAt }
            let newestVersion = ofTarget.first?.packageVersion
            let candidates = ofTarget.filter { $0.packageVersion == newestVersion }
            let preferred = candidates.sorted { published($0, repository: repository) && !published($1, repository: repository) }
            for record in preferred {
                let path = BootstrapRootPath.rebased(record.path, onto: recordsRoot)
                guard (try? verify(path: path, digest: record.digest)) != nil else { continue }
                result.append(DevelopmentDistributionPackage(artifactID: record.artifactID, bootstrap: target, packageID: record.packageID,
                    version: record.packageVersion, path: path, digest: record.digest, published: published(record, repository: repository)))
                break
            }
        }
        return Snapshot(projectID: id, title: manifest["displayName"]?.stringValue ?? folderName, blocker: blocker, packages: result)
    }
    static func verify(path: String, digest: String) throws -> URL {
        guard let dataRoot = CanonicalPath.resolve(DataFolder.app.root.path),
              let root = CanonicalPath.resolve(DataFolder.app.root.appendingPathComponent("Builds").path), root == dataRoot + "/Builds",
              let canonical = CanonicalPath.resolve(path), CanonicalPath.isCanonical(canonical, inside: root), canonical.hasSuffix(".deb"),
              regular(canonical), hash(canonical) == digest else {
            throw ApelinError(.conflict, "构建产物不存在、超出 Builds 或摘要不匹配。请重新构建。")
        }
        return URL(fileURLWithPath: canonical)
    }
    private static func openRegular(_ path: String) -> FileHandle? {
        guard regular(path), let root = CanonicalPath.resolve(DataFolder.app.root.path),
              let canonical = CanonicalPath.resolve(path), CanonicalPath.isCanonical(canonical, inside: root) else { return nil }
        let parts = canonical.dropFirst(root.count + 1).split(separator: "/").map(String.init)
        guard let leaf = parts.last else { return nil }
        var directory = Darwin.open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        defer { Darwin.close(directory) }
        for part in parts.dropLast() {
            let next = openat(directory, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { return nil }
            Darwin.close(directory); directory = next
        }
        let descriptor = openat(directory, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            Darwin.close(descriptor); return nil
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }
    private static func bounded(_ path: String) -> Data? {
        guard let handle = openRegular(path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 1_048_577), data.count <= 1_048_576 else { return nil }
        return data
    }
    private static func regular(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }
    private static func hash(_ path: String) -> String? {
        guard let file = openRegular(path) else { return nil }
        defer { try? file.close() }
        var hash = SHA256()
        do {
            while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        } catch { return nil }
        return "sha256:" + hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    private static func published(_ record: Record, repository: DistributionRepository?) -> Bool {
        guard let repository, let project = DataFolder.app.project(named: repository.projectName),
              let root = CanonicalPath.resolve(project.path), let projects = CanonicalPath.resolve(DataFolder.app.projects.path),
              root == projects + "/" + repository.projectName,
              let debs = CanonicalPath.resolve(root + "/debs"), debs == root + "/debs" else { return false }
        let version = record.packageVersion.replacingOccurrences(of: ":", with: "%3a")
        let name = "\(record.packageID)_\(version)_\(record.architecture).deb"
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.+-~_%")
        guard !name.hasPrefix("."), name.count <= 255, name.dropLast(4).allSatisfy(allowed.contains) else { return false }
        let path = debs + "/" + name
        return regular(path) && hash(path) == record.digest
    }
}
