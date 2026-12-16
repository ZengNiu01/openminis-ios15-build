@testable import ApelinToolchain
import Foundation
import XCTest

 final class DownloadTests: XCTestCase {
     func test_resumes_verified_prefix_and_restarts_corruption() async throws {
        let root = URL(fileURLWithPath: "/private/tmp/apelin-toolchain-test-" + UUID().uuidString)
        try directory(root); defer { try? FileManager.default.removeItem(at: root) }
        let body = Data((0 ..< 128).map(UInt8.init))
        let source = try ToolchainSource(productID: "fixture", version: "27.0", url: localRequire(URL(string: "https://download.invalid/CLTools_Executables.pkg")), size: 128)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RangeFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        for corrupt in [false, true] {
            let prefix = Data(body.prefix(8))
            try (corrupt ? Data(repeating: 255, count: 8) : prefix).write(to: root.appendingPathComponent("source.pkg"))
            try writeJSON(ResumableDownload.Receipt(source: source, validator: "fixture-v1", bytes: 8, prefixSHA256: sha256(prefix)), to: root.appendingPathComponent("download.json"))
            RangeFixture.expectedOffset = corrupt ? 0 : 8
            let file = try await ResumableDownload.run(source, in: root, progress: { _ in }, session: session)
            localExpect(try Data(contentsOf: file) == body)
            let receipt = try JSONDecoder().decode(ResumableDownload.Receipt.self, from: Data(contentsOf: root.appendingPathComponent("download.json")))
            localExpect(receipt.bytes == 128)
            localExpect(receipt.prefixSHA256 == sha256(body))
        }
    }

    /// Several ranges in flight: the file is the body in order, every request
    /// after the first carries If-Range, the receipt names the whole file, and a
    /// validator that changes mid-download, or a range answered 200, restarts it.
     func test_parallel_ranges_assemble_in_order_and_refuse_A_changed_package() async throws {
        let root = URL(fileURLWithPath: "/private/tmp/apelin-toolchain-test-" + UUID().uuidString)
        try directory(root); defer { try? FileManager.default.removeItem(at: root) }
        let body = Data((0 ..< 1000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        let source = try ToolchainSource(productID: "fixture", version: "27.0", url: localRequire(URL(string: "https://ranges.invalid/CLTools_Executables.pkg")), size: Int64(body.count))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AnyRangeFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        AnyRangeFixture.body = body
        for mode in [AnyRangeFixture.Mode.normal, .changeValidator, .fullAnswer] {
            AnyRangeFixture.mode = mode
            try? FileManager.default.removeItem(at: root.appendingPathComponent("download.json"))
            let attempt = { try await ResumableDownload.run(source, in: root, progress: { _ in }, session: session, rangeBytes: 64, parallelRanges: 4) }
            if mode == .normal {
                let file = try await attempt()
                localExpect(try Data(contentsOf: file) == body)
                let receipt = try JSONDecoder().decode(ResumableDownload.Receipt.self, from: Data(contentsOf: root.appendingPathComponent("download.json")))
                localExpect(receipt.bytes == Int64(body.count))
                localExpect(receipt.prefixSHA256 == sha256(body))
                localExpect(AnyRangeFixture.missingIfRange == 0)
            } else {
                await localExpectThrows( (any Error).self) { _ = try await attempt() }
            }
        }
    }

    /// A later range refused outright (429, no validator) is not a changed
    /// package: the verified prefix and its receipt stay for the next attempt.
     func test_refused_range_keeps_the_verified_prefix() async throws {
        let root = URL(fileURLWithPath: "/private/tmp/apelin-toolchain-test-" + UUID().uuidString)
        try directory(root); defer { try? FileManager.default.removeItem(at: root) }
        let body = Data((0 ..< 1000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        let source = try ToolchainSource(productID: "fixture", version: "27.0", url: localRequire(URL(string: "https://ranges.invalid/CLTools_Executables.pkg")), size: Int64(body.count))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AnyRangeFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        AnyRangeFixture.body = body
        AnyRangeFixture.mode = .throttled
        // One range of 64, then 64–319 side by side, the last of them refused.
        await localExpectThrows( (any Error).self) {
            _ = try await ResumableDownload.run(source, in: root, progress: { _ in }, session: session, rangeBytes: 64, parallelRanges: 4)
        }
        let receipt = try JSONDecoder().decode(ResumableDownload.Receipt.self, from: Data(contentsOf: root.appendingPathComponent("download.json")))
        localExpect(receipt.bytes == 256)
        localExpect(receipt.prefixSHA256 == sha256(body.prefix(256)))
    }

    /// A range body longer than asked for is refused, not held.
     func test_overlong_range_is_refused() async throws {
        let root = URL(fileURLWithPath: "/private/tmp/apelin-toolchain-test-" + UUID().uuidString)
        try directory(root); defer { try? FileManager.default.removeItem(at: root) }
        let source = try ToolchainSource(productID: "fixture", version: "27.0", url: localRequire(URL(string: "https://ranges.invalid/CLTools_Executables.pkg")), size: 256)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AnyRangeFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        AnyRangeFixture.body = Data(repeating: 1, count: 256)
        AnyRangeFixture.mode = .overlong
        await localExpectThrows( (any Error).self) {
            _ = try await ResumableDownload.run(source, in: root, progress: { _ in }, session: session, rangeBytes: 64, parallelRanges: 2)
        }
    }
}

/// Answers any `bytes=a-b` range of `body`, as the CDN does.
private final class AnyRangeFixture: URLProtocol, @unchecked Sendable {
    enum Mode { case normal, changeValidator, fullAnswer, overlong, throttled }
    // XCTest runs this case serially; URLProtocol callbacks may still run in
    // parallel. Protect both snapshots and counters, rather than suppressing
    // isolation checks with Swift 5.10's nonisolated(unsafe).
    private static let state = FixtureState((body: Data(), mode: Mode.normal, missing: 0))
    static var body: Data {
        get { state.withValue { $0.body } }
        set { state.withValue { $0.body = newValue } }
    }
    static var mode: Mode {
        get { state.withValue { $0.mode } }
        set { state.withValue { $0.mode = newValue } }
    }
    static var missingIfRange: Int { state.withValue { $0.missing } }
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "ranges.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let (body, mode) = Self.state.withValue { ($0.body, $0.mode) }
        guard let range = request.value(forHTTPHeaderField: "Range"), range.hasPrefix("bytes=") else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        let bounds = range.dropFirst(6).split(separator: "-").compactMap { Int($0) }
        let start = bounds[0], end = bounds[1]
        if start > 0 && request.value(forHTTPHeaderField: "If-Range") == nil {
            Self.state.withValue { $0.missing += 1 }
        }
        let tag = mode == .changeValidator && start >= 256 ? "fixture-v2" : "fixture-v1"
        if mode == .fullAnswer, start > 0 {
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["ETag": tag])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if mode == .throttled, start >= 256 {
            let response = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: [:])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: ["Content-Range": "bytes \(start)-\(end)/\(body.count)", "ETag": tag])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: mode == .overlong ? body : body.subdata(in: start ..< end + 1))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class RangeFixture: URLProtocol, @unchecked Sendable {
    private static let offset = FixtureState(0)
    static var expectedOffset: Int {
        get { offset.withValue { $0 } }
        set { offset.withValue { $0 = newValue } }
    }
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "download.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let start = Self.expectedOffset
        guard request.value(forHTTPHeaderField: "Range") == "bytes=\(start)-127",
              start == 0 || request.value(forHTTPHeaderField: "If-Range") == "fixture-v1"
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: ["Content-Range": "bytes \(start)-127/128", "ETag": "fixture-v1"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((start ..< 128).map(UInt8.init)))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
