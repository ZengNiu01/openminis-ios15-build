import ApelinCore
@testable import ApelinEnvironment
import ApelinProject
import ApelinProtocol
import Darwin
import Foundation
import XCTest

/// Actual production importer/extractor fixtures. Requires the native macOS
/// Swift package harness; adding these tests is not evidence they ran on Linux.
final class SourceArchiveTests: XCTestCase {
    private func prepared(_ entries: [ArchiveFixture.Entry], name: String = "Upload", kind: ArchiveFixture.Kind = .zip, fileName: String = "upload.zip") throws -> (TemporaryHome, SourceArchiveImport, URL) {
        let home = try TemporaryHome(self)
        let archive = home.home.appendingPathComponent("upload.zip")
        try ArchiveFixture.write(entries, kind: kind, to: archive)
        let fd = open(archive.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        XCTAssertGreaterThanOrEqual(fd, 0)
        let input = OwnedDescriptor(adopting: fd)
        let request = SourceArchiveImportRequest(source: DescriptorSlot(index: 0), fileName: fileName, projectName: name)
        let importer = try SourceArchiveImport(request, descriptors: [input], layout: home.layout)
        let staging = try home.layout.makeStaging(UUID().uuidString)
        return (home, importer, staging)
    }

    func testImportPreservesOriginalManifestAndNeverExecutesScripts() throws {
        let original = Data(#"{"projectID":"upstream","kind":"app","external":{"script":"run.sh"}}"#.utf8)
        let script = Data("touch SHOULD_NOT_EXIST\n".utf8)
        let (home, importer, staging) = try prepared([
            .init(name: "repo/apelin-project.json", data: original),
            .init(name: "repo/Makefile", data: Data("include $(THEOS)/makefiles/common.mk\n".utf8)),
            .init(name: "repo/Package.swift", data: Data("// swift-tools-version:5.9\n".utf8)),
            .init(name: "repo/run.sh", data: script, mode: 0o755),
        ])
        let result = try importer.run(staging: staging, reporter: .silent)
        let root = URL(fileURLWithPath: try XCTUnwrap(result["path"]?.stringValue))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Source/repo/apelin-project.json")), original)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Source/repo/run.sh")), script)
        XCTAssertNotEqual(result["projectID"]?.stringValue, "upstream")
        XCTAssertEqual(result["buildState"]?.stringValue, "sourceImportedNeedsBuildConfiguration")
        XCTAssertEqual(Set(result["detectedFiles"]?.arrayValue?.compactMap(\.stringValue) ?? []), ["Source/repo/Makefile", "Source/repo/Package.swift", "Source/repo/apelin-project.json"])
        let wrapper = try StrictJSON.parse(Data(contentsOf: root.appendingPathComponent("apelin-project.json")))
        XCTAssertEqual(wrapper["kind"]?.stringValue, "workspace")
        XCTAssertNil(wrapper["external"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("SHOULD_NOT_EXIST").path))
        XCTAssertTrue(root.path.hasPrefix(home.layout.data.projects.path + "/"))
    }

    func testExistingProjectIsNeverOverwritten() throws {
        let (home, importer, staging) = try prepared([.init(name: "a.c", data: Data("source".utf8))])
        let existing = try ProjectStore(dataFolder: home.layout.data).createEmpty(name: "Upload")
        let manifest = URL(fileURLWithPath: existing.path).appendingPathComponent("apelin-project.json")
        let before = try Data(contentsOf: manifest)
        XCTAssertThrowsError(try importer.run(staging: staging, reporter: .silent))
        XCTAssertEqual(try Data(contentsOf: manifest), before)
    }

    func testBoundImportRetainsCurrentProjectIdentityAndExistingFiles() throws {
        let (home, original, staging) = try prepared([.init(name: "plugin/Makefile", data: Data("source".utf8))], name: "MustNotCreate")
        let existing = try ProjectStore(dataFolder: home.layout.data).createEmpty(name: "Current")
        let root = URL(fileURLWithPath: existing.path)
        let manifest = try Data(contentsOf: root.appendingPathComponent("apelin-project.json"))
        try Data("keep".utf8).write(to: root.appendingPathComponent("keep.txt"))
        let request = SourceArchiveImportRequest(source: DescriptorSlot(index: 0), fileName: "upload.zip",
                                                projectName: "MustNotCreate", targetProjectID: existing.projectID)
        let importer = try SourceArchiveImport(request, descriptors: [original.descriptor], layout: home.layout)
        let result = try importer.run(staging: staging, reporter: .silent)
        XCTAssertEqual(result["projectID"]?.stringValue, existing.projectID)
        XCTAssertEqual(result["name"]?.stringValue, "Current")
        XCTAssertEqual(result["importedIntoExistingProject"]?.boolValue, true)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("apelin-project.json")), manifest)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("keep.txt")), "keep")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Source/plugin/Makefile")), "source")
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.layout.data.projects.appendingPathComponent("MustNotCreate").path))
    }

    func testBoundImportConflictNeverCreatesFallbackProject() throws {
        let (home, original, staging) = try prepared([.init(name: "new.c", data: Data("new".utf8))], name: "Fallback")
        let existing = try ProjectStore(dataFolder: home.layout.data).createEmpty(name: "Current")
        let source = URL(fileURLWithPath: existing.path).appendingPathComponent("Source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        try Data("keep".utf8).write(to: source.appendingPathComponent("old.c"))
        let request = SourceArchiveImportRequest(source: DescriptorSlot(index: 0), fileName: "upload.zip",
                                                projectName: "Fallback", targetProjectID: existing.projectID)
        let importer = try SourceArchiveImport(request, descriptors: [original.descriptor], layout: home.layout)
        XCTAssertThrowsError(try importer.run(staging: staging, reporter: .silent))
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("old.c")), "keep")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent("new.c").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.layout.data.projects.appendingPathComponent("Fallback").path))
    }

    func testMissingBoundProjectFailsWithoutCreatingFallback() throws {
        let (home, original, staging) = try prepared([.init(name: "new.c", data: Data("new".utf8))], name: "Fallback")
        let request = SourceArchiveImportRequest(source: DescriptorSlot(index: 0), fileName: "upload.zip",
                                                projectName: "Fallback", targetProjectID: "missing-project")
        let importer = try SourceArchiveImport(request, descriptors: [original.descriptor], layout: home.layout)
        XCTAssertThrowsError(try importer.run(staging: staging, reporter: .silent))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.layout.data.projects.appendingPathComponent("Fallback").path))
    }

    func testRejectsTraversalAndWindowsPaths() throws {
        for path in ["../escape", "/absolute", "C:/drive", "dir\\file"] {
            let (_, importer, staging) = try prepared([.init(name: path, data: Data("x".utf8))])
            XCTAssertThrowsError(try importer.run(staging: staging, reporter: .silent), path)
        }
    }

    func testLinkChainsRemainInsideSource() throws {
        let (_, importer, staging) = try prepared([
            .init(name: "file.c", data: Data("x".utf8)), .init(name: "alias", symlink: "file.c"),
        ])
        let result = try importer.run(staging: staging, reporter: .silent)
        XCTAssertNotNil(result["projectID"]?.stringValue)
        for target in ["../../outside", "/etc/passwd", "C:/outside", "alias"] {
            let (_, bad, stage) = try prepared([.init(name: "alias", symlink: target)])
            XCTAssertThrowsError(try bad.run(staging: stage, reporter: .silent), target)
        }
    }

    func testSymlinkParentCannotRedirectExtraction() throws {
        let (_, importer, staging) = try prepared([
            .init(name: "folder", symlink: "other"), .init(name: "folder/a.c", data: Data("x".utf8)),
        ])
        XCTAssertThrowsError(try importer.run(staging: staging, reporter: .silent))
    }

    func testRejectsDuplicateNormalizedNamesAndWrongFormat() throws {
        let (_, duplicate, staging) = try prepared([
            .init(name: "a.c", data: Data("first".utf8)), .init(name: "./a.c", data: Data("second".utf8)),
        ])
        XCTAssertThrowsError(try duplicate.run(staging: staging, reporter: .silent))
        let (_, tar, stage) = try prepared([.init(name: "a.c", data: Data("x".utf8))], kind: .tarZstd)
        XCTAssertThrowsError(try tar.run(staging: stage, reporter: .silent))
    }

    func testRawNULIsRejectedBeforeCStringConversion() throws {
        let (home, importer, staging) = try prepared([.init(name: "nameX.c", data: Data("x".utf8))])
        let archive = home.home.appendingPathComponent("upload.zip")
        var bytes = try Data(contentsOf: archive)
        let pattern = Data("nameX.c".utf8)
        var offset = bytes.startIndex
        while let range = bytes.range(of: pattern, in: offset..<bytes.endIndex) {
            bytes[range.lowerBound + 4] = 0
            offset = range.upperBound
        }
        // Same inode: the descriptor importer actually holds sees the mutation.
        let writer = open(archive.path, O_WRONLY | O_TRUNC)
        XCTAssertGreaterThanOrEqual(writer, 0)
        defer { close(writer) }
        try bytes.withUnsafeBytes { buffer in
            XCTAssertEqual(write(writer, buffer.baseAddress, buffer.count), buffer.count)
        }
        XCTAssertThrowsError(try importer.run(staging: staging, reporter: .silent))
    }

    func testExpandedSizeAndEntryLimitsAndCancellation() throws {
        let (home, importer, staging) = try prepared([.init(name: "a.c", data: Data(repeating: 0x61, count: 4096))])
        let archive = home.home.appendingPathComponent("upload.zip")
        let fd = open(archive.path, O_RDONLY)
        defer { close(fd) }
        XCTAssertThrowsError(try SourceZIPDirectory.validate(fd, maximumEntries: 0, maximumBytes: 1 << 20))
        XCTAssertThrowsError(try SourceZIPDirectory.validate(fd, maximumEntries: 10, maximumBytes: 1))
        let flag = CancellationFlag(); flag.cancel()
        XCTAssertThrowsError(try importer.run(staging: staging, reporter: TaskReporter(cancellation: flag) { _, _ in }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.layout.data.projects.appendingPathComponent("Upload").path))
    }

    private let formats: [(String, ArchiveFixture.Kind)] = [
        ("source.zip", .zip), ("source.tar", .tar),
        ("source.tar.gz", .tarGzip), ("source.tgz", .tarGzip),
        ("source.tar.xz", .tarXZ), ("source.txz", .tarXZ),
        ("source.tar.bz2", .tarBzip2), ("source.tbz2", .tarBzip2),
        ("source.tar.zst", .tarZstd), ("source.tzst", .tarZstd),
    ]

    private func overwrite(_ data: Data, home: TemporaryHome) throws {
        let fd = open(home.home.appendingPathComponent("upload.zip").path, O_WRONLY | O_TRUNC)
        guard fd >= 0 else { throw ArchiveExtractor.posix("mutate fixture") }
        defer { close(fd) }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                guard count > 0 else { throw ArchiveExtractor.posix("write fixture") }
                offset += count
            }
        }
    }

    func testEverySupportedSuffixImportsDotRootAndTopLevelDirectory() throws {
        for (fileName, kind) in formats {
            let (_, importer, staging) = try prepared([
                .init(name: "./", directory: true), .init(name: "./repo/", directory: true),
                .init(name: "./repo/main.c", data: Data("int value;\n".utf8)),
                .init(name: "./repo/alias", symlink: "main.c"),
            ], kind: kind, fileName: fileName)
            let result = try importer.run(staging: staging, reporter: .silent)
            let root = URL(fileURLWithPath: try XCTUnwrap(result["path"]?.stringValue))
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Source/repo/main.c")), Data("int value;\n".utf8), fileName)
            XCTAssertEqual(result["buildState"]?.stringValue, "sourceImportedNeedsBuildConfiguration")
        }
    }

    func testAllContainersShareTraversalDuplicatesControlAndLinkPolicy() throws {
        for (fileName, kind) in formats {
            for path in ["../escape", "/absolute", "C:/drive", "dir\\file", "bad\u{7f}name", "bad\nname"] {
                let (_, importer, staging) = try prepared([.init(name: path, data: Data("x".utf8))], kind: kind, fileName: fileName)
                XCTAssertThrowsError(try importer.run(staging: staging, reporter: .silent), fileName + ":" + path)
            }
            let (_, duplicate, stage) = try prepared([.init(name: "a.c", data: Data()), .init(name: "./a.c", data: Data())], kind: kind, fileName: fileName)
            XCTAssertThrowsError(try duplicate.run(staging: stage, reporter: .silent), fileName)
            let (_, link, linkStage) = try prepared([.init(name: "alias", symlink: "../../escape")], kind: kind, fileName: fileName)
            XCTAssertThrowsError(try link.run(staging: linkStage, reporter: .silent), fileName)
        }
    }

    func testSuffixAndRealContainerCompressionMustAgree() throws {
        for (actual, kind) in formats {
            for advertised in ["x.zip", "x.tar", "x.tar.gz", "x.tar.xz", "x.tar.bz2", "x.tar.zst"] {
                if try SourceArchiveFormat.named(actual) == SourceArchiveFormat.named(advertised) { continue }
                let (_, importer, staging) = try prepared([.init(name: "a.c", data: Data("x".utf8))], kind: kind, fileName: advertised)
                XCTAssertThrowsError(try importer.run(staging: staging, reporter: .silent), actual + " as " + advertised)
            }
        }
        for name in ["x.gz", "x.xz", "x.bz2", "x.zst", "x.7z", "x.rar", "x.cpio", "x.tar.lz4"] {
            XCTAssertThrowsError(try SourceArchiveFormat.named(name), name)
        }
    }

    func testEveryContainerRejectsTruncationAndNoProjectIsPublished() throws {
        for (fileName, kind) in formats {
            let (home, importer, staging) = try prepared([.init(name: "a.c", data: Data(repeating: 97, count: 4096))], kind: kind, fileName: fileName)
            let data = try Data(contentsOf: home.home.appendingPathComponent("upload.zip"))
            try overwrite(Data(data.prefix(data.count / 2)), home: home)
            XCTAssertThrowsError(try importer.run(staging: staging, reporter: .silent), fileName)
            XCTAssertFalse(FileManager.default.fileExists(atPath: home.layout.data.projects.appendingPathComponent("Upload").path))
        }
    }

    func testGzipCRCAndISIZEAreValidatedIndependentlyOfLibarchive() throws {
        for trailerOffset in [8, 4] {
            let (home, importer, staging) = try prepared([.init(name: "a.c", data: Data("x".utf8))], kind: .tarGzip, fileName: "x.tgz")
            var bytes = try Data(contentsOf: home.home.appendingPathComponent("upload.zip"))
            bytes[bytes.count - trailerOffset] ^= 1
            try overwrite(bytes, home: home)
            XCTAssertThrowsError(try importer.run(staging: staging, reporter: .silent))
        }
    }

    func testTarLongPAXNameAndMetadataAreValidated() throws {
        let name = "repo/" + String(repeating: "a", count: 140) + ".c"
        let (_, importer, staging) = try prepared([.init(name: name, data: Data("payload".utf8))], kind: .tar, fileName: "x.tar")
        let result = try importer.run(staging: staging, reporter: .silent)
        let root = URL(fileURLWithPath: try XCTUnwrap(result["path"]?.stringValue))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Source/" + name)), Data("payload".utf8))
    }

    private func tarHeader(_ name: String, type: UInt8 = 48, size: Int = 0) -> Data {
        var bytes = [UInt8](repeating: 0, count: 512)
        for (offset, value) in [(0, name), (100, "0000644"), (124, String(format: "%011o", size)), (257, "ustar")] {
            for (index, byte) in value.utf8.enumerated() { bytes[offset + index] = byte }
        }
        bytes[156] = type
        for index in 148..<156 { bytes[index] = 32 }
        let sum = bytes.reduce(0) { $0 + Int($1) }
        let checksum = Array(String(format: "%06o", sum).utf8) + [0, 32]
        for index in 0..<8 { bytes[148 + index] = checksum[index] }
        return Data(bytes)
    }

    func testGNUlongnamePayloadAndUnsafeOverride() throws {
        for name in ["repo/" + String(repeating: "b", count: 150), "../escape", "bad\u{0}hidden"] {
            let (home, importer, staging) = try prepared([.init(name: "placeholder", data: Data())], kind: .tar, fileName: "x.tar")
            let payload = Data((name + "\0").utf8)
            var bytes = tarHeader("././@LongLink", type: 76, size: payload.count)
            bytes.append(payload); bytes.append(Data(repeating: 0, count: (512 - payload.count % 512) % 512))
            bytes.append(tarHeader("placeholder")); bytes.append(Data(repeating: 0, count: 1024))
            try overwrite(bytes, home: home)
            if name.hasPrefix("repo/") {
                XCTAssertNotNil(try importer.run(staging: staging, reporter: .silent)["projectID"])
            } else { XCTAssertThrowsError(try importer.run(staging: staging, reporter: .silent)) }
        }
    }

    func testTarRejectsMetadataPayloadTruncationAndHardlinksAndSpecialFiles() throws {
        for type: UInt8 in [120, 76, 49, 51, 54, 83] {
            let (home, importer, staging) = try prepared([.init(name: "placeholder", data: Data())], kind: .tar, fileName: "x.tar")
            var bytes = tarHeader("name", type: type, size: type == 120 || type == 76 ? 512 : 0)
            if type != 120 && type != 76 { bytes.append(Data(repeating: 0, count: 1024)) }
            try overwrite(bytes, home: home)
            XCTAssertThrowsError(try importer.run(staging: staging, reporter: .silent))
        }
    }

    func testTarEndMarkerAndPostEndPayloadAreRequiredAndChecked() throws {
        for suffix in [Data(repeating: 0, count: 512), Data(repeating: 0, count: 1024) + Data(repeating: 97, count: 512)] {
            let (home, importer, staging) = try prepared([.init(name: "placeholder", data: Data())], kind: .tar, fileName: "x.tar")
            try overwrite(tarHeader("a.c") + suffix, home: home)
            XCTAssertThrowsError(try importer.run(staging: staging, reporter: .silent))
        }
    }

    func testCompressedSingleFileIsNotATarDirectoryArchive() throws {
        let (home, importer, staging) = try prepared([.init(name: "a.c", data: Data())], kind: .tarGzip, fileName: "x.tar.gz")
        // Valid gzip of a single text file, not TAR. No shell or script involved.
        let textGzip = Data(base64Encoded: "H4sIAAAAAAACA8tIzcnJVyjPL8pJAQCFEUoNCwAAAA==")!
        try overwrite(textGzip, home: home)
        XCTAssertThrowsError(try importer.run(staging: staging, reporter: .silent))
    }

    func testTarRawNULAndRootFileCannotDisappearDuringNormalization() throws {
        for name in ["name\0hidden", "./"] {
            let (home, importer, staging) = try prepared([.init(name: "a.c", data: Data())], kind: .tar, fileName: "x.tar")
            try overwrite(tarHeader(name) + Data(repeating: 0, count: 1024), home: home)
            XCTAssertThrowsError(try importer.run(staging: staging, reporter: .silent))
        }
    }

    func testTarValidatorEnforcesQuotaAndRewinds() throws {
        let (home, _, staging) = try prepared([.init(name: "a.c", data: Data(repeating: 97, count: 4096))], kind: .tarXZ, fileName: "x.txz")
        let fd = open(home.home.appendingPathComponent("upload.zip").path, O_RDONLY)
        defer { close(fd) }
        XCTAssertThrowsError(try SourceTARDirectory.validate(fd, format: .tarXZ, in: staging, maximumEntries: 10, maximumBytes: 1, reporter: .silent))
        try SourceTARDirectory.validate(fd, format: .tarXZ, in: staging, maximumEntries: 10, maximumBytes: 8192, reporter: .silent)
        XCTAssertEqual(lseek(fd, 0, SEEK_CUR), 0)
    }

    func testUploadedTemplateThroughProductionImporterWhenProvided() throws {
        guard let path = ProcessInfo.processInfo.environment["APELIN_SOURCE_ARCHIVE_FIXTURE"] else {
            throw XCTSkip("Set APELIN_SOURCE_ARCHIVE_FIXTURE to the supplied GitHubTweakTemplate-v1.tar.gz; no uploaded code is executed")
        }
        let (home, importer, staging) = try prepared([.init(name: "placeholder", data: Data())], kind: .tarGzip, fileName: "GitHubTweakTemplate-v1.tar.gz")
        try overwrite(Data(contentsOf: URL(fileURLWithPath: path)), home: home)
        let result = try importer.run(staging: staging, reporter: .silent)
        let root = URL(fileURLWithPath: try XCTUnwrap(result["path"]?.stringValue))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Source/GitHubTweakTemplate/Sources/Tweak.m").path))
        XCTAssertEqual(result["buildState"]?.stringValue, "sourceImportedNeedsBuildConfiguration")
    }
}
