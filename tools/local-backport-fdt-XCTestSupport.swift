// Swift 5.9 XCTest equivalents of the original Swift Testing assertions.
// These are real assertions: failed requirements throw and stop the case;
// expected errors check the actual error type or Equatable error value.
import XCTest

func localExpect(_ condition: Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(condition, message, file: file, line: line)
}

func localRequire<T>(_ value: @autoclosure () throws -> T?, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) throws -> T {
    try XCTUnwrap(try value(), message, file: file, line: line)
}

private struct LocalRequirementFailure: Error {}

@discardableResult
func localRequire(_ condition: @autoclosure () throws -> Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) throws -> Bool {
    guard try condition() else {
        XCTFail(message.isEmpty ? "Required condition was false" : message, file: file, line: line)
        throw LocalRequirementFailure()
    }
    return true
}

private func localCheckError(_ error: Error, expected: Error.Type, message: String, file: StaticString, line: UInt) {
    XCTAssertTrue(expected == Error.self || type(of: error) == expected,
                  message.isEmpty ? "Expected \(expected), received \(error)" : message, file: file, line: line)
}

func localExpectThrows<R>(_ expected: Error.Type, _ message: String = "", file: StaticString = #filePath, line: UInt = #line, _ operation: () throws -> R) {
    do {
        _ = try operation()
        XCTFail(message.isEmpty ? "Expected \(expected), but no error was thrown" : message, file: file, line: line)
    } catch { localCheckError(error, expected: expected, message: message, file: file, line: line) }
}

func localExpectThrows<E: Error & Equatable, R>(_ expected: E, _ message: String = "", file: StaticString = #filePath, line: UInt = #line, _ operation: () throws -> R) {
    do {
        _ = try operation()
        XCTFail(message.isEmpty ? "Expected \(expected), but no error was thrown" : message, file: file, line: line)
    } catch { XCTAssertEqual(error as? E, expected, message, file: file, line: line) }
}

func localExpectThrows<R>(_ expected: Error.Type, _ message: String = "", file: StaticString = #filePath, line: UInt = #line, _ operation: () async throws -> R) async {
    do {
        _ = try await operation()
        XCTFail(message.isEmpty ? "Expected \(expected), but no error was thrown" : message, file: file, line: line)
    } catch { localCheckError(error, expected: expected, message: message, file: file, line: line) }
}

func localExpectThrows<E: Error & Equatable, R>(_ expected: E, _ message: String = "", file: StaticString = #filePath, line: UInt = #line, _ operation: () async throws -> R) async {
    do {
        _ = try await operation()
        XCTFail(message.isEmpty ? "Expected \(expected), but no error was thrown" : message, file: file, line: line)
    } catch { XCTAssertEqual(error as? E, expected, message, file: file, line: line) }
}
