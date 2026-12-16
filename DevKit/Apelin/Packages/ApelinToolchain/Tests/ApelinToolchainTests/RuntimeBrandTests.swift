@testable import ApelinToolchain
import CryptoKit
import Foundation
import XCTest

final class RuntimeBrandTests: XCTestCase {
    private func sample() throws -> (data: Data, mark: Int, directory: Int, hashes: Int, code: Int) {
        let resources = try localRequire(Bundle.module.resourceURL)
        let url = resources.appendingPathComponent("Fixtures/input/FixtureCodesigned")
        var image = try MachOImage(Data(contentsOf: url))
        let text = try localRequire(image.commands.firstIndex {
            $0.kind == 0x19 && (try? $0.bytes.fixedString(8 ..< 24)) == "__TEXT"
        })
        try localRequire(image.commands[text].bytes.number(64, as: UInt32.self) >= 2)
        // C++ tools have full-width names without a terminating NUL.
        image.commands[text].bytes.replaceSubrange(152 ..< 168, with: Data("__gcc_except_tab".utf8))
        let data = try image.signed(identifier: "runtime-brand-fixture")
        let signed = try MachOImage(data)
        var offset = 32
        var mark: Int?
        for command in signed.commands {
            defer { offset += command.bytes.count }
            guard command.kind == 0x19 else { continue }
            let count = try Int(command.bytes.number(64, as: UInt32.self))
            for index in 0 ..< count {
                let section = 72 + index * 80
                if try command.bytes.fixedString(section ..< section + 16) == "__text" {
                    mark = offset + section + 24
                }
            }
        }
        let signature = try localRequire(signed.commands.first { $0.kind == 0x1D })
        let start = try Int(signature.bytes.number(8, as: UInt32.self))
        let count = try Int(data.number(start + 8, as: UInt32.self, big: true))
        var directory: Int?
        for index in 0 ..< count where try data.number(start + 12 + index * 8, as: UInt32.self, big: true) == 0 {
            directory = try start + Int(data.number(start + 16 + index * 8, as: UInt32.self, big: true))
        }
        let cd = try localRequire(directory)
        return try (data, localRequire(mark), cd, cd + Int(data.number(cd + 16, as: UInt32.self, big: true)), signed.firstContent)
    }

    private func brand(_ data: Data, mark: Int, directory: Int, hashes: Int) -> Data {
        var result = data
        // A synthetic jbrand with the required XOR checksum; no device ID.
        result.put(UInt64(0x0102_0304_0506_0700), at: mark)
        result.put(UInt32(2).bigEndian, at: directory + 12)
        result.replaceSubrange(hashes ..< hashes + 32, with: Data(SHA256.hash(data: result.prefix(4096))))
        return result
    }

     func test_restores_only_the_runtime_metadata() throws {
        let fixture = try sample()
        let branded = brand(fixture.data, mark: fixture.mark, directory: fixture.directory, hashes: fixture.hashes)
        localExpect(try removingRuntimeBrand(from: branded) == fixture.data)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try branded.write(to: file)
        localExpect(try matchesToolchainDigest(file, expected: sha256(fixture.data)))
        localExpect(try Data(contentsOf: file) == branded, "verification does not write the installed tool")
    }

    func test_rejects_changes_outside_the_runtime_metadata() throws {
        for case0 in (["code", "signature", "mark", "dependency", "entitlements", "signature index"] as [String]) {
            try case_rejects_changes_outside_the_runtime_metadata(change: case0)
        }
    }

    private 
    func case_rejects_changes_outside_the_runtime_metadata(change: String) throws {
        let fixture = try sample()
        var changed = brand(fixture.data, mark: fixture.mark, directory: fixture.directory, hashes: fixture.hashes)
        switch change {
        case "code":
            changed[fixture.code] ^= 1
            let page = fixture.code / 4096
            let range = try page * 4096 ..< min((page + 1) * 4096, Int(changed.number(fixture.directory + 32, as: UInt32.self, big: true)))
            changed.replaceSubrange(fixture.hashes + page * 32 ..< fixture.hashes + (page + 1) * 32, with: Data(SHA256.hash(data: changed.subdata(in: range))))
        case "signature": changed[fixture.hashes] ^= 1
        case "mark":
            changed[fixture.mark] ^= 1
            changed.replaceSubrange(fixture.hashes ..< fixture.hashes + 32, with: Data(SHA256.hash(data: changed.prefix(4096))))
        case "entitlements":
            let key = try localRequire(changed.range(of: Data("platform-application".utf8)))
            changed[key.lowerBound] ^= 1
        case "signature index":
            let image = try MachOImage(changed)
            let command = try localRequire(image.commands.first { $0.kind == 0x1D })
            let signature = try Int(command.bytes.number(8, as: UInt32.self))
            changed.put(UInt32.max.bigEndian, at: signature + 8)
        default:
            let name = Data("/usr/lib/".utf8)
            let range = try localRequire(changed.range(of: name))
            changed[range.lowerBound + 1] ^= 1
            changed.replaceSubrange(fixture.hashes ..< fixture.hashes + 32, with: Data(SHA256.hash(data: changed.prefix(4096))))
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try changed.write(to: file)
        localExpect(try !matchesToolchainDigest(file, expected: sha256(fixture.data)))
    }

     func test_malformed_data_stays_A_mismatch() throws {
        let fixture = try sample()
        for data in [Data(), Data(fixture.data.prefix(32)), Data(fixture.data.dropLast(1))] {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            try data.write(to: file)
            localExpect(try !matchesToolchainDigest(file, expected: sha256(fixture.data)))
        }
    }
}
