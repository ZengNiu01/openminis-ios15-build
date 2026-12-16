@testable import ApelinMachO
import Foundation
import XCTest

/// The fixtures are built by `Fixtures/build.sh` and committed; the UUIDs
/// below are what that build produced and change only when it is rerun.
final class MachOImageTests: XCTestCase {
    static func fixture(_ name: String) throws -> String {
        let url = try localRequire(Bundle.module.url(forResource: "binaries/\(name)", withExtension: nil))
        return url.path
    }

     func test_thin_signed_dylib() throws {
        let image = try MachOImage(contentsOfFile: Self.fixture("ios-arm64.dylib"))
        localExpect(!image.isUniversal)
        let slice = try localRequire(image.slices.first)
        localExpect(image.slices.count == 1)
        localExpect(slice.architecture == "arm64")
        localExpect(slice.fileType == .dynamicLibrary)
        localExpect(slice.isSixtyFourBit)
        localExpect(!slice.isBigEndian)
        localExpect(slice.offset == 0)
        localExpect(slice.uuid == UUID(uuidString: "7ED9C56B-2EC0-3990-AAF7-B8801C595574"))
        localExpect(slice.installName == "@rpath/ApelinFixture.dylib")
        localExpect(slice.linkedLibraries == [
            "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation",
            "/usr/lib/libSystem.B.dylib",
        ])
        localExpect(slice.isCodeSigned)
        localExpect(!slice.isEncrypted)

        let entitlements = try localRequire(try image.entitlementsDictionary(of: slice))
        localExpect(entitlements["dev.openminis.devkit.fixture"] as? Bool == true)

        let inspection = try image.inspect(slice)
        localExpect(inspection.platform == .iOS)
        localExpect(inspection.platform?.name == "iOS")
        localExpect(inspection.minimumOS == "16.0.0")
        localExpect(inspection.runpaths == ["@loader_path/Frameworks"])
        localExpect(inspection.segments.map(\.name) == ["__TEXT", "__DATA_CONST", "__LINKEDIT"])
        let text = try localRequire(inspection.segments.first)
        localExpect(text.sections.contains("__text"))
        localExpect(text.protections == "r-x")
        localExpect(text.fileOffset == 0)
        localExpect(inspection.flags.contains("TWOLEVEL"))
        localExpect(inspection.flags.contains("DYLDLINK"))
        localExpect(inspection.loadCommands.map(\.name).contains("LC_ID_DYLIB"))
        localExpect(inspection.loadCommands.map(\.name).contains("LC_LOAD_WEAK_DYLIB"))
        localExpect(inspection.loadCommands.allSatisfy { !$0.name.hasPrefix("0x") })
        localExpect(inspection.signingIdentifier == "dev.openminis.devkit.fixture")
        localExpect(inspection.isAdHoc == true)
        localExpect(inspection.teamIdentifier == nil)
        localExpect(inspection.entryOffset == nil)
        localExpect(inspection.symbolCount != nil)
        localExpect(inspection.encryptionMethod == 0)
    }

     func test_fat_executable() throws {
        let image = try MachOImage(contentsOfFile: Self.fixture("macos-fat"))
        localExpect(image.isUniversal)
        localExpect(image.slices.map(\.architecture) == ["x86_64", "arm64"])
        localExpect(image.slices.map(\.uuid) == [
            UUID(uuidString: "0CC81FA2-7A61-347B-AA43-6F7C2EA2722F"),
            UUID(uuidString: "51905831-E7CA-3458-8C26-609F70FB2DDA"),
        ])
        for slice in image.slices {
            localExpect(slice.fileType == .executable)
            localExpect(slice.offset > 0)
            localExpect(slice.isCodeSigned)
            localExpect(slice.headerFlags & 0x200000 != 0) // MH_PIE
            let inspection = try image.inspect(slice)
            localExpect(inspection.platform == .macOS)
            localExpect(inspection.minimumOS == "13.0.0")
            localExpect(inspection.entryOffset != nil)
            localExpect(inspection.segments.first?.name == "__PAGEZERO")
            localExpect(inspection.segments.first?.protections == "---")
            localExpect(inspection.isAdHoc == true)
            localExpect(try image.entitlements(of: slice) == nil)
        }
    }

     func test_unsigned_arm_64_e() throws {
        let image = try MachOImage(contentsOfFile: Self.fixture("ios-arm64e-unsigned"))
        let slice = try localRequire(image.slices.first)
        localExpect(slice.architecture == "arm64e")
        localExpect(slice.uuid == UUID(uuidString: "7E06CB6F-558F-3F05-A49A-CFE6B4BCA99B"))
        localExpect(!slice.isCodeSigned)
        localExpect(try image.entitlements(of: slice) == nil)
        let inspection = try image.inspect(slice)
        localExpect(inspection.flags.contains("PIE"))
        localExpect(inspection.signingIdentifier == nil)
        localExpect(inspection.platform == .iOS)
        localExpect(inspection.dyldInfo == nil, "chained fixups")
    }

    /// The same flat lookup through two linkers: CLT 15.3's threaded binds
    /// keep each slot's signature, CLT 15.0's plain opcodes bind them unsigned.
     func test_arm_64_e_binds_that_keep_or_drop_pointer_signatures() throws {
        let threaded = try MachOImage(contentsOfFile: Self.fixture("ios-arm64e-threaded-binds"))
        let threadedSlice = try localRequire(threaded.slices.first)
        let kept = try localRequire(try threaded.inspect(threadedSlice).dyldInfo)
        localExpect(kept.bindsAreThreaded)
        localExpect(kept.rebaseByteCount == 0)
        localExpect(!kept.dropsPointerSignatures)

        let plain = try MachOImage(contentsOfFile: Self.fixture("ios-arm64e-plain-binds"))
        let slice = try localRequire(plain.slices.first)
        localExpect(slice.architecture == "arm64e")
        let dropped = try localRequire(try plain.inspect(slice).dyldInfo)
        localExpect(!dropped.bindsAreThreaded)
        localExpect(dropped.rebaseByteCount > 0)
        localExpect(dropped.bindByteCount > 0)
        localExpect(dropped.dropsPointerSignatures)
    }

     func test_every_source_reads_the_same() throws {
        let path = try Self.fixture("macos-fat")
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let descriptor = open(path, O_RDONLY)
        localExpect(descriptor >= 0)
        defer { close(descriptor) }
        let fromDescriptor = try MachOImage(descriptor: descriptor)
        let fromData = try MachOImage(data: data)
        localExpect(fromDescriptor.slices == fromData.slices)
        localExpect(try fromDescriptor.inspect(fromDescriptor.slices[1]) == fromData.inspect(fromData.slices[1]))
    }

     func test_data_with_non_zero_start_index() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: Self.fixture("ios-arm64.dylib")))
        let padded = Data([0xAA, 0xBB]) + data
        let sliced = padded[padded.startIndex + 2 ..< padded.endIndex]
        localExpect(sliced.startIndex == 2)
        let image = try MachOImage(data: sliced)
        let slice = try localRequire(image.slices.first)
        localExpect(slice.installName == "@rpath/ApelinFixture.dylib")
        localExpect(try image.inspect(slice).runpaths == ["@loader_path/Frameworks"])
        localExpect(try image.entitlements(of: slice) != nil)
    }

     func test_architecture_names() {
        localExpect(architectureName(cpuType: 0x0100_000C, cpuSubtype: 2) == "arm64e")
        localExpect(architectureName(cpuType: 0x0100_000C, cpuSubtype: Int32(bitPattern: 0x8000_0002)) == "arm64e")
        localExpect(architectureName(cpuType: 0x0100_0007, cpuSubtype: 3) == "x86_64")
        localExpect(architectureName(cpuType: 99, cpuSubtype: 1) == "cputype 99 subtype 1")
    }
}

/// Hostile and broken input: every case throws, none traps.
final class MachOImageDamageTests: XCTestCase {
     func test_not_mach_O() {
        localExpectThrows( FormatFailure.notRecognised) { try MachOImage(data: Data("#!/bin/sh\nexit 0\n".utf8)) }
        localExpectThrows( FormatFailure.notRecognised) { try MachOImage(data: Data()) }
    }

     func test_truncated_header() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: MachOImageTests.fixture("ios-arm64.dylib")))
        localExpectThrows( FormatFailure.self) { try MachOImage(data: data.prefix(100)) }
        localExpectThrows( FormatFailure.self) { try MachOImage(data: data.prefix(20)) }
    }

     func test_fat_count_out_of_range() {
        var data = Data([0xCA, 0xFE, 0xBA, 0xBE, 0x00, 0x00, 0x03, 0xE8])
        data.append(Data(count: 64))
        localExpectThrows( FormatFailure.damaged("its list of architectures could not be read")) {
            try MachOImage(data: data)
        }
    }

     func test_fat_slice_outside_file() {
        var data = Data([0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 1])
        // cputype, subtype, offset 0x1000, size 0x1000, align
        data.append(contentsOf: [0x01, 0, 0, 0x0C, 0, 0, 0, 0, 0, 0, 0x10, 0, 0, 0, 0x10, 0, 0, 0, 0, 14])
        localExpectThrows( FormatFailure.self) { try MachOImage(data: data) }
    }

     func test_load_commands_larger_than_file() throws {
        var data = try Data(contentsOf: URL(fileURLWithPath: MachOImageTests.fixture("ios-arm64.dylib")))
        data.replaceSubrange(20 ..< 24, with: [0xFF, 0xFF, 0xFF, 0x7F]) // sizeofcmds
        localExpectThrows( FormatFailure.self) { try MachOImage(data: data) }
    }

     func test_zero_sized_load_command() throws {
        var data = try Data(contentsOf: URL(fileURLWithPath: MachOImageTests.fixture("ios-arm64.dylib")))
        data.replaceSubrange(36 ..< 40, with: [0, 0, 0, 0]) // first command's cmdsize
        localExpectThrows( FormatFailure.damaged("part of its header is the wrong size")) { try MachOImage(data: data) }
    }

     func test_dylib_name_offset_outside_command() throws {
        let path = try MachOImageTests.fixture("ios-arm64.dylib")
        var data = try Data(contentsOf: URL(fileURLWithPath: path))
        let image = try MachOImage(data: data)
        let inspection = try image.inspect(image.slices[0])
        // Point LC_ID_DYLIB's name offset past the end of the command.
        var offset = 32
        for command in inspection.loadCommands {
            if command.name == "LC_ID_DYLIB" {
                break
            }
            offset += Int(command.byteCount)
        }
        data.replaceSubrange(offset + 8 ..< offset + 12, with: [0xFF, 0, 0, 0])
        let damaged = try MachOImage(data: data)
        localExpect(damaged.slices[0].installName == nil)
    }

    /// Thousands of single-byte corruptions of the header and command region.
    /// Each parse either succeeds or throws; any trap fails the whole run.
     func test_corrupted_bytes_never_trap() throws {
        let original = try Data(contentsOf: URL(fileURLWithPath: MachOImageTests.fixture("ios-arm64.dylib")))
        let image = try MachOImage(data: original)
        let signature = try localRequire(image.slices[0].signature)
        var generator = SplitMix64(seed: 0xA9E1_1D00)
        let regions = [0 ..< 1200, Int(signature.offset) ..< Int(signature.offset) + 256]
        for iteration in 0 ..< 4000 {
            var data = original
            let region = regions[iteration % regions.count]
            for _ in 0 ..< 1 + Int(generator.next() % 3) {
                let position = region.lowerBound + Int(generator.next() % UInt64(region.count))
                data[position] = UInt8(truncatingIfNeeded: generator.next())
            }
            guard let damaged = try? MachOImage(data: data) else { continue }
            for slice in damaged.slices {
                _ = try? damaged.inspect(slice)
                _ = try? damaged.entitlements(of: slice)
            }
        }
    }
}

/// A seeded generator so a failing input can be reproduced.
struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
