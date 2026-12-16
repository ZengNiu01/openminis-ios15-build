import Foundation
import ApelinCore
import ApelinProtocol
import CryptoKit
import Darwin

/// Copies a verified native build into the issuing chat's actual attachment
/// bucket. Guest paths are returned only after bytes are present and rehashed.
enum DevelopmentArtifactAttachments {
    static func export(_ artifact: BuildArtifact, sessionID: String) throws -> [String: Any] {
        guard UUID(uuidString: sessionID) != nil, !artifact.artifactID.isEmpty,
              let recorded = artifact.path else { throw MinisDevFailure(code: "artifact_unavailable", message: "产物缺少真实路径或会话身份。") }
        let folder = DataFolder(home: RoothideRoot.mobileHome(for: Bundle.main.bundlePath))
        let path = BootstrapRootPath.rebased(recorded, onto: folder.root.path)
        let verified = try DevelopmentDistributionArtifacts.verify(path: path, digest: artifact.digest)
        let targetRoot = AIChatViewModel.minisPersistentBase.appendingPathComponent(sessionID, isDirectory: true)
            .appendingPathComponent("attachments/builds", isDirectory: true)
        try FileManager.default.createDirectory(at: targetRoot, withIntermediateDirectories: true)
        // File name is derived from an ID digest, never an untrusted package path.
        let stem = SHA256.hash(data: Data(artifact.artifactID.utf8)).map { String(format: "%02x", $0) }.joined()
        let target = targetRoot.appendingPathComponent(stem + ".deb")
        let temporary = targetRoot.appendingPathComponent(UUID().uuidString + ".tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try FileManager.default.copyItem(at: verified, to: temporary)
        let expected = artifact.digest.replacingOccurrences(of: "sha256:", with: "")
        let handle = try FileHandle(forReadingFrom: temporary); defer { try? handle.close() }
        var hash = SHA256()
        while let bytes = try handle.read(upToCount: 1 << 20), !bytes.isEmpty { hash.update(data: bytes) }
        let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == expected else { throw MinisDevFailure(code: "artifact_changed", message: "产物在导出期间发生变化，未展示附件。") }
        guard Darwin.rename(temporary.path, target.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let guest = "/var/minis/attachments/builds/" + target.lastPathComponent
        return ["artifactID": artifact.artifactID, "sha256": actual, "path": guest,
                "minis_url": "minis://attachments/builds/" + target.lastPathComponent,
                "name": artifact.packageID + "_" + artifact.version + ".deb",
                "bytes": (try target.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0]
    }
}
