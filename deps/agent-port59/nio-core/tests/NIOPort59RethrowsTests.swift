// SPDX-License-Identifier: Apache-2.0
// Add to the copied NIOCoreTests target; no production Agent changes.
@_spi(CustomByteBufferAllocator) import NIOCore
import NIOEmbedded
import XCTest

final class NIOPort59RethrowsTests: XCTestCase {
    private final class Sentinel: Error {}
    private struct Prefix: NIOBinaryIntegerEncodingStrategy {
        let requiredBytesHint: Int
        func readInteger<T: FixedWidthInteger>(as: T.Type, from buffer: inout ByteBuffer) -> T? {
            buffer.readInteger(as: T.self)
        }
        func writeInteger<T: FixedWidthInteger>(_ integer: T, to buffer: inout ByteBuffer) -> Int {
            buffer.writeInteger(UInt8(integer))
        }
    }
    private func buffer() -> ByteBuffer {
        var b = ByteBufferAllocator().buffer(capacity: 16)
        b.writeBytes([1, 2, 3])
        return b
    }
    private func sameError(_ expected: Sentinel, _ body: () throws -> Void,
                           file: StaticString = #filePath, line: UInt = #line) {
        do { try body(); XCTFail("callback error was swallowed", file: file, line: line) }
        catch { XCTAssertTrue((error as AnyObject) === expected, file: file, line: line) }
    }
    // This function deliberately has no throws and uses no try: it is a compile-time
    // acceptance fixture for every legacy overload, including the SPI and deprecated one.
    func testAllNonthrowingCallsNeedNoTry() {
        var b = buffer()
        XCTAssertEqual(b.withUnsafeMutableReadableBytes { $0.count }, 3)
        XCTAssertGreaterThanOrEqual(b.withUnsafeMutableWritableBytes { $0.count }, 0)
        XCTAssertEqual(b.withVeryUnsafeBytes { $0.count }, b.capacity)
        XCTAssertEqual(b.withVeryUnsafeMutableBytes { $0.count }, b.capacity)
        XCTAssertEqual(b.withUnsafeReadableBytes { $0.count }, 3)
        XCTAssertEqual(b.withUnsafeReadableBytesWithStorageManagement { p, _ in p.count }, 3)
        XCTAssertEqual(b.withVeryUnsafeBytesWithStorageManagement { p, _ in p.count }, b.capacity)
        XCTAssertEqual(b.withVeryUnsafeMutableBytesWithStorageManagement { p, _ in p.count }, b.capacity)
        XCTAssertEqual(b.writeWithUnsafeMutableBytes(minimumWritableBytes: 1) { p in p[0] = 4; return 1 }, 1)
        XCTAssertEqual(b.writeWithUnsafeMutableBytes { _ in 0 }, 0)
        XCTAssertEqual(b.readWithUnsafeReadableBytes { _ in 0 }, 0)
        XCTAssertEqual(b.readWithUnsafeMutableReadableBytes { _ in 0 }, 0)
        let immutableTuple: String = b.readWithUnsafeReadableBytes { _ in (0, "immutable") }
        let mutableTuple: String = b.readWithUnsafeMutableReadableBytes { _ in (0, "mutable") }
        XCTAssertEqual(immutableTuple, "immutable")
        XCTAssertEqual(mutableTuple, "mutable")
        let view = b.readableBytesView
        XCTAssertEqual(view.withUnsafeBytes { $0.count }, b.readableBytes)
        XCTAssertEqual(view.withContiguousStorageIfAvailable { $0.count }, b.readableBytes)
        var unique = ByteBufferAllocator().buffer(capacity: 8)
        unique.writeInteger(UInt8(9))
        XCTAssertEqual(unique.modifyIfUniquelyOwned { $0.readableBytes }, 1)
        XCTAssertEqual(b.writeLengthPrefixed(strategy: Prefix(requiredBytesHint: 1)) { $0.writeBytes([7, 8]) }, 3)
        let box = NIOLoopBoundBox.makeBoxSendingValue(1, eventLoop: EmbeddedEventLoop())
        XCTAssertEqual(box.withValue { $0 += 1; return $0 }, 2)
    }
    func testReaderWriterIndicesCommitOnlyOnSuccess() {
        var b = buffer()
        let originalReader = b.readerIndex
        let originalWriter = b.writerIndex
        let e = Sentinel()
        sameError(e) { _ = try b.readWithUnsafeReadableBytes { _ -> Int in throw e } }
        sameError(e) { _ = try b.readWithUnsafeMutableReadableBytes { p -> Int in p[0] = 42; throw e } }
        sameError(e) { let _: String = try b.readWithUnsafeReadableBytes { _ -> (Int, String) in throw e } }
        sameError(e) { let _: String = try b.readWithUnsafeMutableReadableBytes { _ -> (Int, String) in throw e } }
        sameError(e) { _ = try b.writeWithUnsafeMutableBytes(minimumWritableBytes: 32) { p -> Int in p[0] = 99; throw e } }
        sameError(e) { _ = try b.writeWithUnsafeMutableBytes { _ -> Int in throw e } }
        XCTAssertEqual(b.readerIndex, originalReader)
        XCTAssertEqual(b.writerIndex, originalWriter)
        // Callback memory writes and capacity growth are not transactional upstream.
        XCTAssertEqual(b.getInteger(at: 0, as: UInt8.self), 42)
        XCTAssertGreaterThanOrEqual(b.writableBytes, 32)
        XCTAssertEqual(b.readWithUnsafeReadableBytes { _ in 1 }, 1)
        let value: String = b.readWithUnsafeMutableReadableBytes { _ in (1, "ok") }
        XCTAssertEqual(value, "ok")
        XCTAssertEqual(b.readerIndex, originalReader + 2)
    }
    func testDirectAndForwardingCallsPreserveErrorIdentity() {
        var b = buffer()
        let e = Sentinel()
        sameError(e) { let _: Int = try b.withUnsafeMutableReadableBytes { _ in throw e } }
        sameError(e) { let _: Int = try b.withUnsafeMutableWritableBytes { _ in throw e } }
        sameError(e) { let _: Int = try b.withVeryUnsafeBytes { _ in throw e } }
        sameError(e) { let _: Int = try b.withVeryUnsafeMutableBytes { _ in throw e } }
        sameError(e) { let _: Int = try b.withUnsafeReadableBytes { _ in throw e } }
        sameError(e) { let _: Int = try b.withUnsafeReadableBytesWithStorageManagement { _, _ in throw e } }
        sameError(e) { let _: Int = try b.withVeryUnsafeBytesWithStorageManagement { _, _ in throw e } }
        sameError(e) { let _: Int = try b.withVeryUnsafeMutableBytesWithStorageManagement { _, _ in throw e } }
        let view = b.readableBytesView
        sameError(e) { let _: Int = try view.withUnsafeBytes { _ in throw e } }
        sameError(e) { let _: Int? = try view.withContiguousStorageIfAvailable { _ in throw e } }
    }
    func testCopyOnWriteAndUniqueCallbackSkipping() {
        var b = buffer()
        let shared = b
        let e = Sentinel()
        var called = false
        let skipped: Int? = b.modifyIfUniquelyOwned { _ in called = true; return 1 }
        XCTAssertNil(skipped)
        XCTAssertFalse(called)
        sameError(e) { let _: Int = try b.withUnsafeMutableReadableBytes { p in p[0] = 77; throw e } }
        XCTAssertEqual(shared.getInteger(at: 0, as: UInt8.self), 1)
        XCTAssertEqual(b.getInteger(at: 0, as: UInt8.self), 77)
        // Keep shared live through the skip check; do not rely on optimizer lifetimes.
        withExtendedLifetime(shared) {}
        var unique = ByteBufferAllocator().buffer(capacity: 8)
        unique.writeInteger(UInt8(8))
        sameError(e) { let _: Int? = try unique.modifyIfUniquelyOwned { value in
            value.writeInteger(UInt8(9)); throw e
        } }
        XCTAssertEqual(Array(unique.readableBytesView), [8, 9])
    }
    func testLengthPrefixRollbackAndAllReservationSizes() {
        let e = Sentinel()
        for hint in [0, 1, 3] {
            var b = buffer()
            let writer = b.writerIndex
            sameError(e) { _ = try b.writeLengthPrefixed(strategy: Prefix(requiredBytesHint: hint)) { value in
                value.writeBytes([7, 8]); throw e
            } }
            XCTAssertEqual(b.writerIndex, writer)
            XCTAssertEqual(Array(b.readableBytesView), [1, 2, 3])
            XCTAssertEqual(b.writeLengthPrefixed(strategy: Prefix(requiredBytesHint: hint)) { $0.writeBytes([7, 8]) }, 3)
            XCTAssertEqual(Array(b.readableBytesView), [1, 2, 3, 2, 7, 8])
        }
    }
    func testLoopBoundMutationSurvivesThrow() {
        let loop = EmbeddedEventLoop()
        let box = NIOLoopBoundBox.makeBoxSendingValue(4, eventLoop: loop)
        let e = Sentinel()
        sameError(e) { let _: Int = try box.withValue { value in value += 5; throw e } }
        XCTAssertEqual(box.value, 9)
    }
}
