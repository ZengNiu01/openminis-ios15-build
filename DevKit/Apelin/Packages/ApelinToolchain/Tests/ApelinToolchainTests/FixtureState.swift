import Foundation
import XCTest

/// Every read and mutation is synchronous and serialized by the same lock.
/// No inout reference escapes; this is the basis for unchecked Sendable.
final class FixtureState<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withValue<Result>(_ operation: (inout Value) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try operation(&value)
    }
}

final class FixtureStateTests: XCTestCase {
    func testConcurrentUpdatesAreNotLost() {
        let state = FixtureState(0)
        DispatchQueue.concurrentPerform(iterations: 1000) { _ in
            state.withValue { $0 += 1 }
        }
        XCTAssertEqual(state.withValue { $0 }, 1000)
    }

    func testThrownOperationReleasesLock() {
        enum Expected: Error { case failure }
        let state = FixtureState(0)
        XCTAssertThrowsError(try state.withValue { _ in throw Expected.failure })
        state.withValue { $0 += 1 }
        XCTAssertEqual(state.withValue { $0 }, 1)
    }
}
