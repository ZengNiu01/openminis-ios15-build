// Copied from Irisin (MIT, OwnGoal Studio):
// Packages/AptRepository/Tests/AptRepositoryTests/DebianControlTests.swift.

import ApelinDebian
import XCTest

final class DebianControlTests: XCTestCase {
     func test_continuation_and_literal_hash() throws {
        let fields = try DebianControl.parse("Package: aa\nDepends: bb,\n\tcc\nDescription: text # is literal\nConffiles:\n /etc/aa digest\n")
        localExpect(fields["depends"] == "bb, cc")
        localExpect(fields["description"] == "text # is literal")
        localExpect(fields["conffiles"] == " /etc/aa digest")
    }

    func test_malformed_paragraph_is_rejected() {
        for case0 in (["Package: aa\nDepends: bb\nDepends: cc", " depends on nothing", "Package: aa\ninvalid", "Package: aa\nDepends: bb\0cc"] as [String]) {
            case_malformed_paragraph_is_rejected(case0)
        }
    }

    private 
    func case_malformed_paragraph_is_rejected(_ value: String) {
        localExpectThrows( (any Error).self) { try DebianControl.parse(value) }
    }
}
