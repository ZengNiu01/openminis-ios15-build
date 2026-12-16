@testable import ApelinDebArchive
import ApelinDebian
import Foundation
import XCTest

/// The packages this module writes, judged by dpkg's own tool, and a package
/// dpkg-deb built, read by this module's reader. Skipped where `dpkg-deb` is
/// not installed; `make check` needs it on the Mac anyway.
final class DpkgDebTests: XCTestCase {
    static let dpkgDeb: String? = ["/opt/homebrew/bin/dpkg-deb", "/usr/local/bin/dpkg-deb", "/usr/bin/dpkg-deb"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    @discardableResult
    static func run(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = try URL(fileURLWithPath: localRequire(dpkgDeb))
        process.arguments = arguments
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorText = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        localExpect(process.terminationStatus == 0, "dpkg-deb \(arguments.joined(separator: " ")): \(errorText)")
        return String(decoding: data, as: UTF8.self)
    }

    func test_dpkg_deb_accepts_what_we_write() throws {
        try XCTSkipUnless(dpkgDeb != nil, "Original Swift Testing enable condition")
        for case0 in ([PackageLayout.rootless, .roothide] as [PackageLayout]) {
            for case1 in (DebCompression.allCases as [DebCompression]) {
                try case_dpkg_deb_accepts_what_we_write(case0, case1)
            }
        }
    }

    private 
    func case_dpkg_deb_accepts_what_we_write(_ layout: PackageLayout, _ compression: DebCompression) throws {
        let scratch = try Scratch()
        let writer = try samplePackage(layout, compression: compression)
        let deb = scratch.path + "/sample.deb"
        try writer.write(toPath: deb)

        let info = try Self.run(["-I", deb])
        localExpect(info.contains("new Debian package, version 2.0."))
        localExpect(info.contains(" Package: com.example.sample"))
        localExpect(info.contains(" Architecture: \(layout.architecture)"))
        localExpect(try info.contains(" Installed-Size: \(writer.installedSize())"))
        localExpect(info.contains("postinst"))
        localExpect(try Self.run(["-f", deb, "Version"]) == "1.2.3-4\n")

        let listing = try Self.run(["-c", deb])
        let lines = listing.split(separator: "\n")
        localExpect(lines.allSatisfy { $0.contains(" root/wheel ") })
        let prefix = "." + layout.installPrefix
        localExpect(lines.contains {
            $0.hasPrefix("-rwxr-xr-x root/wheel ") && $0.contains(" 3000 ")
                && $0.hasSuffix("\(prefix)/Library/MobileSubstrate/DynamicLibraries/Sample.dylib")
        })
        localExpect(listing.contains("\(prefix)/usr/bin/sample-link -> sample"))
        localExpect(listing.contains("drwx------ root/wheel"))
        localExpect(lines.first?.hasSuffix(" ./") == true)

        // Unpacked by dpkg-deb itself: contents, links and modes as described.
        let root = scratch.path + "/root"
        try Self.run(["-x", deb, root])
        let tool = try String(contentsOfFile: root + layout.commandLineTool(named: "sample"), encoding: .utf8)
        localExpect(tool == "#!/bin/sh\necho sample\n")
        let link = try FileManager.default.destinationOfSymbolicLink(atPath: root + layout.packagePath(for: "/usr/bin/sample-link"))
        localExpect(link == "sample")
        var status = stat()
        let library = try root + layout.tweakLibrary(named: "Sample")
        localExpect(lstat(library, &status) == 0)
        localExpect(status.st_mode & 0o7777 == 0o755)
        let longFile = try root + layout.packagePath(for: "/usr/share/" + String(repeating: "deep-directory-name/", count: 8) + "file.txt")
        localExpect(try String(contentsOfFile: longFile, encoding: .utf8) == "long\n")

        let control = scratch.path + "/control"
        try Self.run(["-e", deb, control])
        localExpect(lstat(control + "/postinst", &status) == 0 && status.st_mode & 0o777 == 0o755)
        let conffile = try layout.packagePath(for: "/etc/sample.conf") + "\n"
        localExpect(try String(contentsOfFile: control + "/conffiles", encoding: .utf8) == conffile)
    }

    func test_reader_reads_what_dpkg_deb_writes() throws {
        try XCTSkipUnless(dpkgDeb != nil, "Original Swift Testing enable condition")
        for case0 in (DebCompression.allCases as [DebCompression]) {
            try case_reader_reads_what_dpkg_deb_writes(case0)
        }
    }

    private 
    func case_reader_reads_what_dpkg_deb_writes(_ compression: DebCompression) throws {
        let scratch = try Scratch()
        let tree = scratch.path + "/tree"
        _ = try scratch.file("tree/DEBIAN/control", """
        Package: com.example.dpkg
        Version: 2:0.9~beta1
        Architecture: iphoneos-arm64
        Maintainer: Example <example@example.com>
        Description: Built by dpkg-deb

        """)
        _ = try scratch.file("tree/DEBIAN/postinst", "#!/bin/sh\nexit 0\n", mode: 0o755)
        _ = try scratch.file("tree/var/jb/usr/bin/tool", "tool\n", mode: 0o755)
        try FileManager.default.createSymbolicLink(atPath: tree + "/var/jb/usr/bin/alias", withDestinationPath: "tool")
        let deb = scratch.path + "/dpkg.deb"
        let flag = switch compression {
        case .zstd: "-Zzstd"
        case .xz: "-Zxz"
        case .gzip: "-Zgzip"
        case .none: "-Znone"
        }
        try Self.run(["--root-owner-group", flag, "-b", tree, deb])

        let contents = try DebArchiveReader.contents(of: .path(deb), contentsLimit: 64)
        let control = try contents.control()
        localExpect(control.package == "com.example.dpkg")
        localExpect(control.version.flatMap(DebianVersion.canonical) == "2:0.9~beta1")
        localExpect(Set(contents.controlFiles.keys) == ["control", "postinst"])
        let byPath = Dictionary(uniqueKeysWithValues: contents.entries.map { ($0.path, $0) })
        localExpect(byPath["/var/jb/usr/bin/tool"]?.contents == Data("tool\n".utf8))
        localExpect(byPath["/var/jb/usr/bin/tool"]?.mode == 0o755)
        localExpect(byPath["/var/jb/usr/bin/alias"]?.kind == .symbolicLink(target: "tool"))
        localExpect(byPath["/var/jb/usr/bin"]?.kind == .directory)
        localExpect(contents.entries.allSatisfy { $0.userID == 0 && $0.groupID == 0 })
    }
}
