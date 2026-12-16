@testable import ApelinToolchain
import Foundation
import XCTest

/// A toolchain tree as setup leaves it, carried out of an installed copy and
/// checked again where it lands.
final class ToolchainTransferTests: XCTestCase {
    /// A tree of a reviewed release and source, so only the files can be wrong.
    private static func installedTree(at root: URL, scheme: Int = ToolchainSetup.schemeVersion) throws -> ToolchainManifest {
        let release = try localRequire(CommandLineToolsSupport.releases.first { !$0.sources.isEmpty })
        let (productID, digest) = try localRequire(release.sources.sorted { $0.key < $1.key }.first)
        let id = String(sha256(Data("\(digest):\(scheme):16.0:base".utf8)).prefix(24))
        let tool = Data("#!/bin/sh\necho ok\n".utf8)
        try directory(root.appendingPathComponent("usr/bin"))
        try directory(root.appendingPathComponent("usr/lib/swift/iphoneos"))
        try tool.write(to: root.appendingPathComponent("usr/bin/tool"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("usr/bin/tool").path)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("usr/bin/alias").path, withDestinationPath: "tool")
        let manifest = ToolchainManifest(
            id: id,
            source: ToolchainSource(productID: productID, version: release.version, url: URL(string: "https://example.invalid/clt.pkg")!, size: 1),
            sourceSHA256: digest,
            retargetSchemeVersion: scheme,
            minimumOS: "16.0",
            components: [.base],
            files: ["usr/bin/tool": sha256(tool)],
            links: ["usr/bin/alias": "tool"],
            stage: .packaging,
            selfTests: []
        )
        try writeJSON(manifest, to: root.appendingPathComponent("manifest.json"))
        return manifest
    }

    private static func scratch() throws -> URL {
        let root = URL(fileURLWithPath: "/private/tmp/apelin-toolchain-transfer-" + UUID().uuidString)
        try directory(root)
        return root
    }

     func test_an_installed_tree_is_copied_out_and_accepted_where_it_lands() throws {
        let root = try Self.scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let installed = root.appendingPathComponent("installed")
        let manifest = try Self.installedTree(at: installed)
        let copy = root.appendingPathComponent("copy")
        let exported = try ToolchainTransfer.exportCopy(installed: installed, to: copy)
        localExpect(exported.id == manifest.id)
        localExpect(FileManager.default.fileExists(atPath: copy.appendingPathComponent("usr/lib/swift/iphoneos").path), "empty folders travel")
        localExpect(try FileManager.default.destinationOfSymbolicLink(atPath: copy.appendingPathComponent("usr/bin/alias").path) == "tool")
        let mode = try FileManager.default.attributesOfItem(atPath: copy.appendingPathComponent("usr/bin/tool").path)[.posixPermissions] as? Int
        localExpect(mode == 0o755)
        localExpect(try ToolchainTransfer.verifyImported(copy).id == manifest.id)

        // Anything beside the manifest's files is refused.
        try Data("extra".utf8).write(to: copy.appendingPathComponent("usr/bin/extra"))
        localExpectThrows( (any Error).self) { try ToolchainTransfer.verifyImported(copy) }
        try FileManager.default.removeItem(at: copy.appendingPathComponent("usr/bin/extra"))
        // And so is a file that changed.
        try Data("#!/bin/sh\nrm -rf /\n".utf8).write(to: copy.appendingPathComponent("usr/bin/tool"))
        localExpectThrows( (any Error).self) { try ToolchainTransfer.verifyImported(copy) }
    }

    /// A folder the check cannot list could hold anything: the import is refused.
     func test_an_unreadable_folder_is_refused() throws {
        let root = try Self.scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let tree = root.appendingPathComponent("tree")
        _ = try Self.installedTree(at: tree)
        let hidden = tree.appendingPathComponent("usr/hidden")
        try directory(hidden)
        try Data("extra".utf8).write(to: hidden.appendingPathComponent("extra"))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: hidden.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hidden.path) }
        localExpectThrows( (any Error).self) { try ToolchainTransfer.verifyImported(tree) }
    }

     func test_a_modified_installed_toolchain_is_not_exported() throws {
        let root = try Self.scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let installed = root.appendingPathComponent("installed")
        _ = try Self.installedTree(at: installed)
        try Data("changed".utf8).write(to: installed.appendingPathComponent("usr/bin/tool"))
        localExpectThrows( (any Error).self) {
            try ToolchainTransfer.exportCopy(installed: installed, to: root.appendingPathComponent("copy"))
        }
    }

     func test_an_identity_that_is_not_setups_is_refused() throws {
        let root = try Self.scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let tree = root.appendingPathComponent("tree")
        let manifest = try Self.installedTree(at: tree)
        // Same files, an ID setup would never give them.
        let forged = ToolchainManifest(
            id: String(repeating: "0", count: 24), source: manifest.source, sourceSHA256: manifest.sourceSHA256,
            retargetSchemeVersion: manifest.retargetSchemeVersion, minimumOS: manifest.minimumOS,
            components: manifest.components, files: manifest.files, links: manifest.links, stage: .packaging, selfTests: []
        )
        try writeJSON(forged, to: tree.appendingPathComponent("manifest.json"))
        localExpectThrows( (any Error).self) { try ToolchainTransfer.verifyImported(tree) }
    }

    /// A tree scheme 2 made, before otool-classic and ranlib: still installed
    /// on devices, exported from them, and taken under its own ID, which is
    /// what setup gave it then.
     func test_an_earlier_schemes_tree_travels_under_its_own_id() throws {
        let root = try Self.scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let installed = root.appendingPathComponent("installed")
        let manifest = try Self.installedTree(at: installed, scheme: 2)
        localExpect(manifest.id != ToolchainSetup.identity(sourceSHA256: manifest.sourceSHA256, minimumOS: "16.0", components: [.base]))
        try ToolchainSetup.verify(manifest, at: installed)
        let copy = root.appendingPathComponent("copy")
        localExpect(try ToolchainTransfer.exportCopy(installed: installed, to: copy).id == manifest.id)
        localExpect(try ToolchainTransfer.verifyImported(copy).retargetSchemeVersion == 2)
    }

     func test_releases_sources_and_schemes_this_apelin_does_not_take_are_refused() throws {
        let release = try localRequire(CommandLineToolsSupport.releases.first { !$0.sources.isEmpty })
        let (productID, digest) = try localRequire(release.sources.first)
        localExpect(ToolchainTransfer.refusal(version: release.version, productID: productID, sourceSHA256: digest, scheme: ToolchainSetup.schemeVersion, swift: false) == nil)
        localExpect(ToolchainTransfer.refusal(version: release.version, productID: productID, sourceSHA256: digest, scheme: 2, swift: false) == nil)
        localExpect(ToolchainTransfer.refusal(version: release.version, productID: productID, sourceSHA256: digest, scheme: 1, swift: false) != nil)
        localExpect(ToolchainTransfer.refusal(version: release.version, productID: productID, sourceSHA256: digest, scheme: ToolchainSetup.schemeVersion + 1, swift: false) != nil)
        localExpect(ToolchainTransfer.refusal(version: release.version, productID: productID, sourceSHA256: String(repeating: "0", count: 64), scheme: 2, swift: false) != nil)
        localExpect(ToolchainTransfer.refusal(version: "1.0", productID: productID, sourceSHA256: digest, scheme: 2, swift: false) != nil)
    }
}
