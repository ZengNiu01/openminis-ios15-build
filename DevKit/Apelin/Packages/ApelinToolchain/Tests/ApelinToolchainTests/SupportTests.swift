@testable import ApelinToolchain
import Foundation
import XCTest

final class SupportTests: XCTestCase {
    func fixture(_ path: String) -> URL {
        Bundle.module.resourceURL!.appendingPathComponent("Fixtures/" + path)
    }

     func test_compatibility_covers_oldest_CP_us_without_conflating_OS_and_CPU() throws {
        let old = try localRequire(CommandLineToolsSupport.release("14.2"))
        for profile in CommandLineToolsSupport.cpuProfiles {
            let fits = old.compatibility.refusal(hostVersion: "16.0", hasFeature: profile.cpuFeatures.contains) == nil
            localExpect(fits == profile.cpuFeatures.contains("FEAT_LRCPC"))
        }
        // iOS 26 cannot supply an A12 with instructions it does not implement.
        let swift = try localRequire(CommandLineToolsSupport.release("27.0")?.swiftSupport)
        localExpect(swift.refusal(hostVersion: "26.0", hasFeature: ["FEAT_LRCPC"].contains) != nil)
        localExpect(old.swiftSupport?.refusal(hostVersion: "16.0", hasFeature: { _ in true })?.contains("not been verified") == true)
    }

     func test_recommendations_are_reviewed_inputs_and_product_I_ds_are_explicit() throws {
        var products = Set<String>()
        for release in CommandLineToolsSupport.releases {
            localExpect(release.reads(sdkVersion: release.recommendedSDK))
            localExpect(release.verifiedSDKs.contains(release.recommendedSDK))
            localExpect(!release.sourceProductIDs.isEmpty)
            for id in release.sourceProductIDs {
                localExpect(products.insert(id).inserted)
                localExpect(release.sources[id]?.count == 64)
                localExpect(CommandLineToolsSupport.refusal(for: release.version, productID: id) == nil)
            }
            localExpect(CommandLineToolsSupport.refusal(for: release.version, productID: "new-product") != nil)
            let encoded = try JSONEncoder().encode(release.compatibility)
            localExpect(try JSONDecoder().decode(ReleaseCompatibility.self, from: encoded) == release.compatibility)
        }
    }

     func test_release_requirements_match_the_reviewed_static_inventories() throws {
        struct Audit: Decodable {
            struct Product: Decodable {
                let version: String
                let sourceSHA256: String
                let selectedFeatureInstructions: [String: Int]
                let baseLibcxxSymbols: [String]
                let unsupportedInstructions: [String: [String: Int]]
            }

            let products: [String: Product]
        }
        let audit = try JSONDecoder().decode(Audit.self, from: Data(contentsOf: fixture("compatibility-audit.json")))
        for release in CommandLineToolsSupport.releases {
            var features = Set<String>()
            for (id, digest) in release.sources {
                let product = try localRequire(audit.products[id])
                localExpect(product.version == release.version)
                localExpect(product.sourceSHA256 == digest)
                localExpect(Set(product.baseLibcxxSymbols) == Set(release.requiredLibcxxSymbols))
                localExpect(product.unsupportedInstructions["apple-a13"]?.isEmpty == true)
                features.formUnion(product.selectedFeatureInstructions.keys.map { "FEAT_" + $0.split(separator: ":")[0] })
            }
            localExpect(features == Set(release.staticInstructionFeatures))
            // A missing SHA3 requirement is justified only by the inventory
            // containing no such instruction anywhere in the host closure.
            if release.clangModuleCPUFeatures.isEmpty {
                localExpect(!features.contains("FEAT_SHA3"))
            }
        }
    }

     func test_old_swift_manifests_still_decode() throws {
        let data = Data(#"{"version":"5.7.2","minimumHost":"17.3.1","cpuFeatures":["FEAT_LRCPC"]}"#.utf8)
        let requirements = try JSONDecoder().decode(SwiftToolchainSupport.self, from: data)
        localExpect(requirements.minimumHostBasis == "verified-policy")
        localExpect(requirements.verifiedHosts.isEmpty)
    }

     func test_newer_base_tools_check_the_actual_runtime_instead_of_guessing_an_OS_version() throws {
        for version in ["16.4", "27.0", "27.2"] {
            let compatibility = try localRequire(CommandLineToolsSupport.release(version)?.compatibility)
            localExpect(compatibility.refusal(hostVersion: "16.2", hasFeature: { _ in true }, hasLibcxxSymbol: { _ in false })?.contains("C++ runtime") == true)
            localExpect(compatibility.refusal(hostVersion: "16.2", hasFeature: { _ in true }, hasLibcxxSymbol: { _ in true }) == nil)
        }
        let older = try localRequire(CommandLineToolsSupport.release("15.3")?.compatibility)
        localExpect(older.refusal(hostVersion: "16.2", hasFeature: { _ in true }, hasLibcxxSymbol: { _ in false }) == nil)
    }

    /// The owner's set (2026-10-21, 27.2 since 2026-11-06): 27.2, 27.0, 16.4, 15.3, 15.0 and 14.2. The
    /// dropped releases are still in Apple's catalog and are refused by name,
    /// with the reason, before anything downloads.
     func test_only_the_kept_releases_are_set_up() throws {
        localExpect(CommandLineToolsSupport.releases.map(\.version) == ["27.2", "27.0", "16.4", "15.3", "15.0", "14.2"])
        for version in ["16.2", "14.3", "13.4", "13.2", "12.5", "12.4"] {
            localExpect(CommandLineToolsSupport.release(version) == nil)
            let message = try localRequire(CommandLineToolsSupport.refusal(for: version, productID: "072-44426"))
            localExpect(message.contains("Command Line Tools \(version) cannot be set up"))
            localExpect(message.contains("Pick one of 27.2, 27.0, 16.4, 15.3, 15.0, 14.2."))
        }
    }

     func test_reviewed_releases_have_no_refusal() {
        for release in CommandLineToolsSupport.releases {
            localExpect(CommandLineToolsSupport.refusal(for: release.version) == nil)
            localExpect(CommandLineToolsSupport.release(release.version) == release)
            for library in release.weakSystemLibraries {
                localExpect(CommandLineToolsSupport.weakSystemLibraryReasons[library] != nil)
            }
        }
    }

    func test_swift_requirements_follow_the_release() throws {
        for (case0, case1, case2, case3) in ([
        ("14.2", "17.3.1", ["FEAT_LRCPC"], true),
        ("14.2", "17.3.0", ["FEAT_LRCPC"], false),
        ("15.0", "17.3.1", ["FEAT_LRCPC"], true),
        ("15.3", "17.3.1", ["FEAT_LRCPC"], true),
        ("15.3", "17.3.0", ["FEAT_LRCPC"], false),
        ("15.0", "26.0.1", [], false),
        ("15.0", "17.3.1", ["FEAT_LRCPC", "FEAT_SHA3"], true),
        ("27.0", "17.3.1", ["FEAT_LRCPC", "FEAT_SHA3", "FEAT_DotProd"], false),
        ("27.0", "26.0.1", ["FEAT_LRCPC", "FEAT_SHA3", "FEAT_DotProd"], true),
        ("27.2", "17.3.1", ["FEAT_LRCPC", "FEAT_SHA3", "FEAT_DotProd"], false),
        ("27.2", "26.0.1", ["FEAT_LRCPC", "FEAT_SHA3"], false),
        ("27.2", "26.0.1", ["FEAT_LRCPC", "FEAT_SHA3", "FEAT_DotProd"], true),
    ] as [(String, String, [String], Bool)]) {
            try case_swift_requirements_follow_the_release(version: case0, host: case1, features: case2, allowed: case3)
        }
    }

    private 
    func case_swift_requirements_follow_the_release(version: String, host: String, features: [String], allowed: Bool) throws {
        let support = try localRequire(CommandLineToolsSupport.release(version)?.swiftSupport)
        localExpect((support.refusal(hostVersion: host, hasFeature: features.contains) == nil) == allowed)
    }

     func test_unreviewed_versions_are_refused_by_name() throws {
        let message = try localRequire(CommandLineToolsSupport.refusal(for: "9.9"))
        localExpect(message.contains("Command Line Tools 9.9"))
        localExpect(message.contains("27.0"))
        let unknown = try localRequire(CommandLineToolsSupport.refusal(for: "unknown"))
        localExpect(unknown.contains("does not say which version"))
    }

     func test_refused_versions_say_why() throws {
        for (version, reason) in CommandLineToolsSupport.refused {
            let message = try localRequire(CommandLineToolsSupport.refusal(for: version))
            localExpect(message.contains(version))
            localExpect(message.contains(reason))
        }
    }

     func test_sdk_reading_follows_major_minor() {
        let release = CommandLineToolsRelease(version: "99.0", newestSDK: "18.2", weakSystemLibraries: [])
        localExpect(release.reads(sdkVersion: "18.2"))
        localExpect(release.reads(sdkVersion: "18.2.1"))
        localExpect(release.reads(sdkVersion: "17.4"))
        localExpect(release.reads(sdkVersion: "18"))
        localExpect(!release.reads(sdkVersion: "18.5"))
        localExpect(!release.reads(sdkVersion: "27.0"))
    }

    /// CLT 13–15's dsymutil copies __eh_frame into the dSYM: its __TEXT then has
    /// file bytes, and the segment's other sections stay virtual at offset 0.
     func test_dsym_with_copied_eh_frame_keeps_virtual_sections() throws {
        let command = 72 + 2 * 80
        var data = Data(count: 32 + command + 8)
        data.put(UInt32(0xFEED_FACF), at: 0)
        data.put(UInt32(0x100000C), at: 4)
        data.put(UInt32(10), at: 12)
        data.put(UInt32(1), at: 16)
        data.put(UInt32(command), at: 20)
        data.put(UInt32(0x19), at: 32)
        data.put(UInt32(command), at: 36)
        data.put(UInt64(32 + command), at: 32 + 40)
        data.put(UInt64(8), at: 32 + 48)
        data.put(UInt32(2), at: 32 + 64)
        data.put(UInt64(0x25E8), at: 32 + 72 + 40) // __text: virtual
        data.put(UInt64(8), at: 32 + 152 + 40) // __eh_frame: copied
        data.put(UInt32(32 + command), at: 32 + 152 + 48)
        _ = try MachOImage(data, allowDSYM: true)
        data.put(UInt32(2), at: 12)
        localExpectThrows( (any Error).self) { try MachOImage(data) }
    }

    /// A dylib image with two loads and one LC_DYLD_CHAINED_FIXUPS whose imports
    /// (format 1) name `names` from library ordinals `ordinals`.
    func chainedImage(_ names: [String], ordinals: [UInt32], shareSuffix: Bool = false) -> Data {
        var pool = Data([0])
        var offsets: [UInt32] = []
        for name in names {
            offsets.append(UInt32(pool.count)); pool.append(contentsOf: name.utf8); pool.append(0)
        }
        if shareSuffix, let last = offsets.last {
            offsets.append(last + 1)
        } // "<name minus first byte>"
        var blob = Data(count: 28)
        blob.put(UInt32(28), at: 8) // imports
        blob.put(UInt32(28 + 4 * offsets.count), at: 12) // symbols
        blob.put(UInt32(offsets.count), at: 16)
        blob.put(UInt32(1), at: 20)
        for (index, offset) in offsets.enumerated() {
            var entry = Data(count: 4)
            entry.put((offset << 9) | (ordinals[min(index, ordinals.count - 1)] & 0xFF), at: 0)
            blob.append(entry)
        }
        blob.append(pool)
        blob.append(Data(count: (8 - blob.count % 8) % 8))
        func load(_ name: String) -> Data {
            var command = Data(count: 24); command.put(UInt32(0xC), at: 0); command.put(UInt32(24), at: 8)
            command.append(contentsOf: name.utf8); command.append(0)
            command.append(Data(count: (8 - command.count % 8) % 8)); command.put(UInt32(command.count), at: 4)
            return command
        }
        let loads = load("/usr/lib/libone.dylib") + load("/usr/lib/libtwo.dylib")
        let commandsSize = loads.count + 16
        var data = Data(count: 32)
        data.put(UInt32(0xFEED_FACF), at: 0); data.put(UInt32(0x100000C), at: 4); data.put(UInt32(6), at: 12)
        data.put(UInt32(3), at: 16); data.put(UInt32(commandsSize), at: 20)
        var fixups = Data(count: 16)
        fixups.put(UInt32(0x8000_0034), at: 0); fixups.put(UInt32(16), at: 4)
        fixups.put(UInt32(32 + commandsSize), at: 8); fixups.put(UInt32(blob.count), at: 12)
        return data + loads + fixups + blob
    }

    func importNames(_ image: MachOImage) throws -> [(name: String, ordinal: UInt32, weak: Bool)] {
        let command = try localRequire(image.commands.first { $0.kind == 0x8000_0034 })
        let offset = try Int(command.bytes.number(8, as: UInt32.self))
        let count = try Int(image.bytes.number(offset + 16, as: UInt32.self))
        let pool = try offset + Int(image.bytes.number(offset + 12, as: UInt32.self))
        return try (0 ..< count).map { index in
            let value = try image.bytes.number(offset + 28 + 4 * index, as: UInt32.self)
            let name = try image.bytes.cString(pool + Int(value >> 9) ..< image.bytes.count)
            return (name, value & 0xFF, value & 0x100 != 0)
        }
    }

     func test_renamed_import_keeps_its_ordinal_and_pool() throws {
        var image = try MachOImage(chainedImage(["_long_old_name", "_other"], ordinals: [1, 2]))
        localExpect(try image.renameImports(["_long_old_name": "_short"]) == ["_long_old_name"])
        let names = try importNames(image)
        localExpect(names.map(\.name) == ["_short", "_other"])
        localExpect(names.map(\.ordinal) == [1, 2])
        localExpect(try image.renameImports(["_absent": "_x"]).isEmpty)
    }

     func test_renaming_refuses_longer_or_shared_names() throws {
        var longer = try MachOImage(chainedImage(["_a"], ordinals: [1]))
        localExpectThrows( (any Error).self) { try longer.renameImports(["_a": "_longer"]) }
        var shared = try MachOImage(chainedImage(["_name"], ordinals: [1], shareSuffix: true))
        localExpectThrows( (any Error).self) { try shared.renameImports(["_name": "_n"]) }
        // The shorter name is the longer one's tail: rewriting it would rewrite both.
        var tail = try MachOImage(chainedImage(["_name"], ordinals: [1], shareSuffix: true))
        localExpectThrows( (any Error).self) { try tail.renameImports(["name": "nam"]) }
    }

    /// An arm64 dylib image with only these loads and run paths.
    func image(loading loads: [String] = [], rpaths: [String] = []) -> Data {
        func command(_ kind: UInt32, header: Int, _ name: String) -> Data {
            var command = Data(count: header); command.put(kind, at: 0); command.put(UInt32(header), at: 8)
            command.append(contentsOf: name.utf8); command.append(0)
            command.append(Data(count: (8 - command.count % 8) % 8)); command.put(UInt32(command.count), at: 4)
            return command
        }
        let commands = loads.map { command(0xC, header: 24, $0) } + rpaths.map { command(0x8000_001C, header: 12, $0) }
        let all = commands.reduce(Data(), +)
        var data = Data(count: 32)
        data.put(UInt32(0xFEED_FACF), at: 0); data.put(UInt32(0x100000C), at: 4); data.put(UInt32(6), at: 12)
        data.put(UInt32(commands.count), at: 16); data.put(UInt32(all.count), at: 20)
        return data + all
    }

    /// libL is loaded by two tools with different run paths, and its libM is
    /// found through the second tool's only after the first's pass went by:
    /// the retarget resolves libM there, so select must have taken that file.
     func test_run_paths_a_later_loader_passes_on_reach_libraries_already_selected() throws {
        let scratch = URL(fileURLWithPath: "/private/tmp/apelin-closure-test-" + UUID().uuidString)
        try directory(scratch); defer { try? FileManager.default.removeItem(at: scratch) }
        let root = try canonical(scratch)
        let files: [String: Data] = Dictionary(uniqueKeysWithValues: DependencyClosure.entryTools.map {
            ("usr/bin/" + $0, image())
        }).merging([
            // ld goes through its dependencies before clang does (the stack's last entry first).
            "usr/bin/ld": image(loading: ["@rpath/libL.dylib"], rpaths: ["@loader_path/../a"]),
            "usr/bin/clang": image(loading: ["@rpath/libL.dylib"], rpaths: ["@loader_path/../b"]),
            "usr/lib/libL.dylib": image(loading: ["@rpath/libM.dylib"]),
            "usr/lib/libM.dylib": image(),
            "usr/b/libM.dylib": image(),
        ]) { _, new in new }
        for (relative, data) in files {
            let url = root.appendingPathComponent(relative)
            try directory(url.deletingLastPathComponent())
            try data.write(to: url)
        }
        var closure = DependencyClosure(root: root, components: [.base])
        let selected = try closure.select()
        let resolved = try closure.resolve("@rpath/libM.dylib", loader: "usr/lib/libL.dylib", rpaths: [])
        localExpect(resolved == "usr/b/libM.dylib")
        localExpect(selected["usr/b/libM.dylib"] != nil)
    }

     func test_weakened_load_marks_its_chained_imports_weak() throws {
        var image = try MachOImage(chainedImage(["_from_one", "_from_two"], ordinals: [1, 2]))
        localExpect(try image.weakenLoads(of: ["/usr/lib/libtwo.dylib"]) == ["/usr/lib/libtwo.dylib"])
        let names = try importNames(image)
        localExpect(names.map(\.weak) == [false, true])
        localExpect(image.commands.filter { $0.kind == 0x8000_0018 }.count == 1)
    }

     func test_swift_links_resolve_inside_the_tree() {
        localExpect(DependencyClosure.lexicallyResolved("swift-frontend", from: "usr/bin/swiftc") == "usr/bin/swift-frontend")
        localExpect(DependencyClosure.lexicallyResolved("../clang/21", from: "usr/lib/swift/clang") == "usr/lib/clang/21")
        localExpect(DependencyClosure.lexicallyResolved("/usr/bin/swift-frontend", from: "usr/bin/swiftc") == nil)
        localExpect(DependencyClosure.lexicallyResolved("../../../../x", from: "usr/bin/swiftc") == nil)
    }

     func test_swift_is_reviewed_for_known_releases() {
        localExpect(CommandLineToolsSupport.releases.filter(\.swift).map(\.version) == ["27.2", "27.0", "15.3", "15.0", "14.2"])
        // 16.4 ships Swift 6.1.2 and says why it does not offer it.
        localExpect(CommandLineToolsSupport.release("16.4")?.swiftUnavailable?.contains("iOS 26") == true)
        for (old, new) in CommandLineToolsSupport.swiftImportRenames {
            localExpect(new.utf8.count <= old.utf8.count)
        }
    }

     func test_weakened_load_survives_signing() throws {
        var image = try MachOImage(Data(contentsOf: fixture("input/FixtureBundle")))
        localExpect(try image.weakenLoads(of: ["/usr/lib/libmissing.dylib"]).isEmpty)
        localExpect(try image.weakenLoads(of: ["/var/jb/usr/lib/libfixturedep.dylib"]) == ["/var/jb/usr/lib/libfixturedep.dylib"])
        try image.retarget(minimumOS: 0x100000) { name, _ in name }
        let reread = try MachOImage(image.signed(identifier: "FixtureBundle"))
        let kinds = try Dictionary(uniqueKeysWithValues: reread.commands
            .filter { [0xC, 0x8000_0018].contains($0.kind) }
            .map { try (MachOImage.name($0), $0.kind) })
        localExpect(kinds["/var/jb/usr/lib/libfixturedep.dylib"] == 0x8000_0018)
        localExpect(kinds["/usr/lib/libSystem.B.dylib"] == 0xC)
    }
}

/// A reviewed release stays reachable when Apple's catalog stops naming it,
/// as 27.0 did once 27.2 came out, while the file was still being served,
/// and is offered no more once Apple stops serving the file too.
final class ReviewedPackageTests: XCTestCase {
    private func listed(_ productID: String, _ version: String) throws -> ToolchainSource {
        try ToolchainSource(
            productID: productID,
            version: version,
            url: localRequire(URL(string: "https://swcdn.apple.com/catalog/\(productID)/CLTools_Executables.pkg")),
            size: 1
        )
    }

     func test_every_reviewed_release_knows_where_its_package_is() throws {
        for release in CommandLineToolsSupport.releases {
            localExpect(!release.packages.isEmpty, "\(release.version) has no package")
            for package in release.packages {
                let source = try localRequire(package.source(version: release.version))
                localExpect(source.url.scheme == "https")
                localExpect(source.url.host?.hasSuffix(".apple.com") == true)
                localExpect(source.url.path.hasSuffix("/CLTools_Executables.pkg"))
                localExpect(source.url.path.contains(package.productID))
                localExpect(source.size > 0)
                localExpect(package.sha256.count == 64)
                localExpect(package.upstreamDigest.count == 40)
                localExpect(source.upstreamDigestAlgorithm == "xar-toc-sha1")
                localExpect(release.sources[package.productID] == package.sha256)
            }
        }
    }

     func test_a_release_Apple_stopped_listing_is_still_offered() throws {
        let newer = try listed("199-00000", "27.3")
        let catalog = try CommandLineToolsSupport.catalog(adding: [listed("082-41241", "16.4"), newer])
        localExpect(catalog.map(\.version) == ["27.3", "27.2", "16.4", "15.3", "15.0", "14.2"])
        let kept = try localRequire(catalog.first { $0.productID == "142-50405" })
        localExpect(kept.url.absoluteString.hasPrefix("https://swcdn.apple.com/content/downloads/53/49/142-50405-"))
        localExpect(CommandLineToolsSupport.refusal(for: kept.version, productID: kept.productID) == nil)
        localExpect(CommandLineToolsSupport.refusal(for: newer.version, productID: newer.productID) != nil)
    }

     func test_a_package_Apple_stopped_serving_is_offered_only_from_its_catalog() {
        let withdrawn = CommandLineToolsSupport.releases.flatMap(\.packages).filter(\.withdrawn).map(\.productID)
        localExpect(withdrawn == ["082-83364"])
        localExpect(!CommandLineToolsSupport.catalog(adding: []).contains { withdrawn.contains($0.productID) })
        // Its review stands: a toolchain of it set up earlier, or sent as a file, still reads.
        localExpect(CommandLineToolsSupport.refusal(for: "27.0", productID: "082-83364") == nil)
    }

     func test_the_catalog_s_own_address_wins() throws {
        let moved = try listed("082-83364", "27.0")
        let catalog = CommandLineToolsSupport.catalog(adding: [moved])
        localExpect(catalog.count(where: { $0.productID == moved.productID }) == 1)
        localExpect(catalog.first { $0.productID == moved.productID } == moved)
    }

     func test_a_package_that_names_no_version_sorts_last() throws {
        let unknown = try listed("001-00000", CommandLineToolsSupport.unknownVersion)
        localExpect(CommandLineToolsSupport.catalog(adding: [unknown]).last == unknown)
    }
}
