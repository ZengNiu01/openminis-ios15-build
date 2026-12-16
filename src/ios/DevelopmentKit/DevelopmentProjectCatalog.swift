// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Darwin
import ApelinCore
import ApelinProtocol
import ImageIO
import UIKit

/// Mirrors Apelin's ProjectSummary.load, using the existing descriptor-bound project scope.
/// The engine owns this directory; this is not the Alpine workspace or an app-container copy.
enum DevelopmentProjectCatalog {
    static func list() throws -> [String: Any] {
        let home = RoothideRoot.mobileHome(for: Bundle.main.bundlePath)
        let folder = DataFolder(home: home)
        guard FileManager.default.fileExists(atPath: folder.projects.path) else { return ["projects": [], "skipped": 0] }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.projects.path).sorted()
        var projects: [[String: Any]] = []
        var seen = Set<String>()
        var skipped = 0
        for name in names {
            guard ProjectName.validate(name) == nil, let url = folder.project(named: name),
                  let root = CanonicalPath.resolve(url.path),
                  let parent = CanonicalPath.resolve(folder.projects.path), root == parent + "/" + name,
                  let manifest = CanonicalPath.resolve(root + "/apelin-project.json"), manifest == root + "/apelin-project.json"
            else { skipped += 1; continue }
            do {
                let raw = Darwin.open(manifest, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                guard raw >= 0 else { skipped += 1; continue }
                let descriptor = OwnedDescriptor(adopting: raw)
                let bytes = try DevelopmentProjectFiles.readBounded(descriptor.rawValue, maximum: DevelopmentProjectFiles.maximumBytes)
                guard bytes.count <= DevelopmentProjectFiles.maximumBytes,
                      let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                      let id = object["projectID"] as? String, !id.isEmpty else { skipped += 1; continue }
                let scope = try DevelopmentProjectFiles.scope(name: name, projectID: id)
                let checked = try DevelopmentProjectFiles.read(path: "apelin-project.json", scope: scope)
                guard let checkedText = checked["text"] as? String,
                      let document = try JSONSerialization.jsonObject(with: Data(checkedText.utf8)) as? [String: Any],
                      document["projectID"] as? String == id, seen.insert(id).inserted else { skipped += 1; continue }
                let attrs = try? FileManager.default.attributesOfItem(atPath: root)
                var row: [String: Any] = ["id": id, "name": name, "path": root,
                    "displayName": document["displayName"] as? String ?? name,
                    "kind": document["kind"] as? String ?? "workspace",
                    "automaticallyNamed": document["autoName"] as? Bool ?? false]
                if let created = attrs?[.creationDate] as? Date { row["created"] = created.timeIntervalSince1970 }
                if let icon = try? DevelopmentProjectFiles.read(path: "apelin-icon.png", scope: scope),
                   let encoded = icon["base64"] as? String, let data = Data(base64Encoded: encoded),
                   let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                   let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 108] as CFDictionary),
                   let png = UIImage(cgImage: thumb).pngData() { row["iconPNGBase64"] = png.base64EncodedString() }
                projects.append(row)
            } catch { skipped += 1 }
        }
        return ["projects": projects, "skipped": skipped]
    }
}
