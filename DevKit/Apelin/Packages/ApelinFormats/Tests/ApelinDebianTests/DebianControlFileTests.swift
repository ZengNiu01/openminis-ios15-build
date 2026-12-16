import ApelinDebian
import Foundation
import XCTest

final class DebianControlFileTests: XCTestCase {
     func test_renders_in_order_with_folded_description() throws {
        var control = DebianControlFile(
            package: "com.example.tool",
            version: "1.0-1",
            architecture: "iphoneos-arm64",
            description: "An example tool\nIt does one thing.\n\n  verbatim line"
        )
        control["Maintainer"] = "Example <example@example.com>"
        control["Depends"] = "firmware (>= 16.0)"
        control["Installed-Size"] = "12"
        localExpect(try control.rendered() == """
        Package: com.example.tool
        Version: 1.0-1
        Architecture: iphoneos-arm64
        Description: An example tool
         It does one thing.
         .
           verbatim line
        Maintainer: Example <example@example.com>
        Depends: firmware (>= 16.0)
        Installed-Size: 12

        """)
    }

     func test_subscript_ignores_case_and_keeps_position() throws {
        var control = DebianControlFile(package: "aa", version: "1", architecture: "all", description: "x")
        control["version"] = "2"
        localExpect(control.fields.map(\.name) == ["Package", "Version", "Architecture", "Description"])
        localExpect(control["VERSION"] == "2")
        control["Architecture"] = nil
        localExpect(control.architecture == nil)
        localExpectThrows( PackageFormatError.self) { try control.rendered() }
    }

     func test_parses_A_template_and_round_trips() throws {
        let template = """
        Package: dev.openminis.devkit
        Name: Apelin
        Version: 1.0
        Architecture: iphoneos-arm64e
        Description: An on-device IDE
         Apelin is an on-device IDE.
         .
         Second paragraph.
        Depends: firmware (>= 16.0), uikittools, launchctl

        """
        let control = try DebianControlFile(parsing: template)
        localExpect(control.fields.map(\.name) == ["Package", "Name", "Version", "Architecture", "Description", "Depends"])
        localExpect(control["description"] == "An on-device IDE\nApelin is an on-device IDE.\n\nSecond paragraph.")
        localExpect(try control.rendered() == template)
        let reparsed = try DebianControl.parse(control.rendered())
        localExpect(reparsed["depends"] == "firmware (>= 16.0), uikittools, launchctl")
    }

    func test_refuses_what_dpkg_would_not_read() {
        for (case0, case1) in ([
        ("Package", "A.upper"), ("Package", "a"), ("Package", "-dash"), ("Package", "has space"),
        ("Version", "1.0-"), ("Version", ""), ("Version", "1 0"),
        ("Architecture", "two words"),
        ("Description", "\nno synopsis"),
        ("Depends", "a\rb"), ("Depends", "a\u{0}b"), ("Depends", ""),
    ] as [(String, String)]) {
            case_refuses_what_dpkg_would_not_read(case0, case1)
        }
    }

    private 
    func case_refuses_what_dpkg_would_not_read(_ field: String, _ value: String) {
        var control = DebianControlFile(package: "com.example", version: "1.0", architecture: "all", description: "x")
        control[field] = value
        localExpectThrows( PackageFormatError.self) { try control.rendered() }
    }

    func test_refuses_bad_field_names() {
        for case0 in (["", "#Comment", "-Dash", "Has:Colon", "Has Space"] as [String]) {
            case_refuses_bad_field_names(case0)
        }
    }

    private 
    func case_refuses_bad_field_names(_ name: String) {
        var control = DebianControlFile(package: "com.example", version: "1.0", architecture: "all", description: "x")
        control[name] = "value"
        localExpectThrows( PackageFormatError.self) { try control.rendered() }
    }

     func test_multiline_field_with_empty_first_line() throws {
        var control = DebianControlFile(package: "com.example", version: "1.0", architecture: "all", description: "x")
        control["Conffiles"] = "\n/etc/example.conf 0123"
        let text = try control.rendered()
        localExpect(text.hasSuffix("Conffiles:\n /etc/example.conf 0123\n"))
        localExpect(try DebianControlFile(parsing: text)["Conffiles"] == "\n/etc/example.conf 0123")
    }
}

final class PackageLayoutTests: XCTestCase {
     func test_flavor_table_matches_the_packager() {
        // Scripts/package-deb.sh: rootless:iphoneos-arm64:/var/jb | roothide:iphoneos-arm64e:
        localExpect(PackageLayout.rootless.installPrefix == "/var/jb")
        localExpect(PackageLayout.rootless.architecture == "iphoneos-arm64")
        localExpect(PackageLayout.rootless.rootfsPrefix == "")
        localExpect(PackageLayout.roothide.installPrefix == "")
        localExpect(PackageLayout.roothide.architecture == "iphoneos-arm64e")
        localExpect(PackageLayout.roothide.rootfsPrefix == "/rootfs")
        localExpect(PackageLayout(architecture: "iphoneos-arm64") == .rootless)
        localExpect(PackageLayout(architecture: "iphoneos-arm64e") == .roothide)
        localExpect(PackageLayout(architecture: "iphoneos-arm") == nil)
    }

     func test_product_paths() throws {
        let rootless = PackageLayout.rootless
        let roothide = PackageLayout.roothide
        localExpect(try rootless.applicationBundle(named: "Example") == "/var/jb/Applications/Example.app")
        localExpect(try roothide.applicationBundle(named: "Example.app") == "/Applications/Example.app")
        localExpect(try rootless.tweakLibrary(named: "Hook")
            == "/var/jb/Library/MobileSubstrate/DynamicLibraries/Hook.dylib")
        localExpect(try rootless.tweakFilter(named: "Hook")
            == "/var/jb/Library/MobileSubstrate/DynamicLibraries/Hook.plist")
        localExpect(try roothide.tweakLibrary(named: "Hook") == "/Library/MobileSubstrate/DynamicLibraries/Hook.dylib")
        localExpect(try rootless.commandLineTool(named: "tool") == "/var/jb/usr/bin/tool")
        localExpect(try roothide.commandLineTool(named: "tool") == "/usr/bin/tool")
        localExpect(try rootless.preferenceBundle(named: "Prefs") == "/var/jb/Library/PreferenceBundles/Prefs.bundle")
        localExpect(try roothide.preferenceLoaderEntry(named: "Prefs")
            == "/Library/PreferenceLoader/Preferences/Prefs.plist")
    }

     func test_logical_and_package_paths_invert() throws {
        for layout in [PackageLayout.rootless, .roothide] {
            for logical in ["/", "/usr/bin/tool", "/Applications/X.app/X"] {
                let packaged = try layout.packagePath(for: logical)
                localExpect(try layout.logicalPath(forPackagePath: packaged) == logical)
            }
        }
        localExpect(try PackageLayout.rootless.packagePath(for: "/") == "/var/jb")
        localExpectThrows( PackageFormatError.self) { try PackageLayout.rootless.logicalPath(forPackagePath: "/usr/bin/x") }
    }

    func test_refuses_non_canonical_logical_paths() {
        for case0 in ([
        "usr/bin/x", "/usr//bin", "/usr/bin/", "/usr/./bin", "/usr/../etc", "/var/jb/usr/bin/x",
        "/rootfs/usr/lib", "/a\u{0}b", "/a\nb", "",
    ] as [String]) {
            case_refuses_non_canonical_logical_paths(case0)
        }
    }

    private 
    func case_refuses_non_canonical_logical_paths(_ path: String) {
        localExpectThrows( PackageFormatError.self) { try PackageLayout.rootless.packagePath(for: path) }
        localExpectThrows( PackageFormatError.self) { try PackageLayout.roothide.packagePath(for: path) }
    }

    func test_refuses_bad_names() {
        for case0 in (["", ".", "..", "a/b", ".app", "a\u{0}"] as [String]) {
            case_refuses_bad_names(case0)
        }
    }

    private 
    func case_refuses_bad_names(_ name: String) {
        localExpectThrows( PackageFormatError.self) { try PackageLayout.rootless.applicationBundle(named: name) }
    }

     func test_placeholders() {
        let plist = "<string>@PREFIX@/usr/libexec/minis-devkitd</string><string>@ROOTFS@/usr/lib</string>"
        localExpect(PackageLayout.rootless.substitutingPlaceholders(in: plist)
            == "<string>/var/jb/usr/libexec/minis-devkitd</string><string>/usr/lib</string>")
        localExpect(PackageLayout.roothide.substitutingPlaceholders(in: plist)
            == "<string>/usr/libexec/minis-devkitd</string><string>/rootfs/usr/lib</string>")
    }

     func test_relative_member_names() throws {
        localExpect(try PackagePath.relative("./") == "")
        localExpect(try PackagePath.relative("./usr/bin/") == "usr/bin")
        localExpect(try PackagePath.relative("usr/./bin/x") == "usr/bin/x")
        localExpectThrows( PackageFormatError.self) { try PackagePath.relative("/etc/passwd") }
        localExpectThrows( PackageFormatError.self) { try PackagePath.relative("./usr/../../etc") }
    }
}
