import Foundation

/// Cancellation-aware delay using the iOS15 concurrency back-deployment API.
/// Avoids exposing the newer Clock/Duration sleep overload in worker code.
public struct CompatibilityDelay: Sendable, Equatable {
    public let nanoseconds: UInt64
    private init(_ value: Double, scale: Double) {
        let nanos = value * scale
        if !nanos.isFinite || nanos >= Double(UInt64.max) { nanoseconds = UInt64.max }
        else { nanoseconds = UInt64(max(0, nanos.rounded(.up))) }
    }
    public static func seconds<T: BinaryInteger>(_ value: T) -> Self { Self(Double(value), scale: 1_000_000_000) }
    public static func seconds(_ value: Double) -> Self { Self(value, scale: 1_000_000_000) }
    public static func milliseconds<T: BinaryInteger>(_ value: T) -> Self { Self(Double(value), scale: 1_000_000) }
    public static func milliseconds(_ value: Double) -> Self { Self(value, scale: 1_000_000) }
    public func sleep() async throws {
        try Task.checkCancellation()
        try await Task<Never, Never>.sleep(nanoseconds: nanoseconds)
    }
}
