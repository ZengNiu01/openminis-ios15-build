// SPDX-License-Identifier: MIT
// Copyright (c) 2026 OwnGoal Studio. See LICENSE.Apelin.
import ApelinCore
import CAppXPC
import ApelinProtocol
import Dispatch
import Foundation
@preconcurrency import XPC

@_silgen_name("xpc_connection_create_mach_service")
private func appCreateMachServiceConnection(
    _ name: UnsafePointer<CChar>,
    _ queue: DispatchQueue?,
    _ flags: UInt64,
) -> xpc_connection_t?

/// The app's connection to apelind, and the `ApelinTransport` under
/// `ApelinService.app`.
///
/// Hello first. A miss means launchd has not started the daemon yet, so it is
/// retried; only after `gracePeriod`, measured from the first miss, does the
/// app fall back to running without it. Each hello has its own bound,
/// because a daemon launchd cannot start leaves the message queued with no
/// error, and each attempt's reply and timeout share a one-shot claim.
///
/// After a hello answers, the connection stays open: a connected app is work
/// that keeps apelind up. If it drops (apelind restarted, idle exit), the
/// next call says hello again on a new connection. Calls made while the app
/// runs without the backend fail with `.backendUnavailable`; each one first
/// tries a single hello, so a daemon started later is found.
final class DaemonClient: ApelinTransport, @unchecked Sendable {
    static let shared = DaemonClient()

    private static let gracePeriod: TimeInterval = 10
    private static let helloTimeout: DispatchTimeInterval = .seconds(5)
    private static let retryDelay: DispatchTimeInterval = .seconds(1)
    /// A call's bound beyond the attach's own wait.
    private static let callMargin: TimeInterval = 30

    private enum State {
        case unknown
        case connected(xpc_connection_t)
        case unprivileged
    }

    private let queue = DispatchQueue(label: "com.zengniu.minis.devkit.client")
    @objc private dynamic var firstMiss: Date?
    private var state = State.unknown
    private var helloWaiters: [(xpc_connection_t?) -> Void] = []

    // Written only on queue. Keep both handshake rounds without recording payloads.
    private var handshakeEvents: [String] = []
    private func traceHello(_ event: String) {
        let time = ISO8601DateFormatter().string(from: Date())
        handshakeEvents.append("\(time) \(event)")
        if handshakeEvents.count > 32 { handshakeEvents.removeFirst() }
    }

    func handshakeSnapshot() async -> [String] {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.handshakeEvents) }
        }
    }

    // MARK: ApelinTransport

    func call(_ request: WireRequest, descriptors: [OwnedDescriptor]) async throws -> (WireReply, [OwnedDescriptor]) {
        return try await callOnce(request, descriptors: descriptors)
    }
    private func callOnce(_ request: WireRequest, descriptors: [OwnedDescriptor]) async throws -> (WireReply, [OwnedDescriptor]) {
        guard let connection = await connection() else {
            throw ApelinError(.backendUnavailable, "Apelin’s background service is not running", reason: .init(rawValue: "transportDisconnected"))
        }
        let wait = (try? JSONCoding.decode(WaitField.self, from: request.payload))?.waitMilliseconds ?? 0
        let margin = DevelopmentOperations.mutates(request.operation) ? Self.callMargin : 10
        let bound = margin + Double(wait) / 1000
        let message = XPCEnvelope.message(for: request, descriptors: descriptors)
        let permit = MinisDevCall.current
        let waiter = DaemonReplyWaiter()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiter.install(continuation)
                guard !Task.isCancelled else {
                    _ = waiter.finish(.failure(CancellationError())); return
                }
                let enqueue = {
                    xpc_connection_send_message_with_reply(connection, message, self.queue) { reply in
                        if xpc_get_type(reply) == AppXPC.typeError {
                            guard waiter.finish(.failure(ApelinError(.unavailable,
                                "Development service connection closed; reconcile before retrying.",
                                reason: .init(rawValue: "transportDisconnected")))) else { return }
                            self.dropped(connection)
                            return
                        }
                        _ = waiter.finish(.success(XPCEnvelope.reply(from: reply, requestID: request.requestID)))
                    }
                    self.queue.asyncAfter(deadline: .now() + bound) {
                        guard !waiter.isFinished else { return }
                        // A slow worker is not proof its daemon is dead. Probe
                        // on this connection once, while the original reply may
                        // still win. Never resend the original mutation.
                        let probe = try! WireRequest(HelloRequest())
                        let once = Once()
                        xpc_connection_send_message_with_reply(connection,
                            XPCEnvelope.message(for: probe, descriptors: []), self.queue) { pong in
                            guard once.claim(), !waiter.isFinished else { return }
                            let (reply, _) = XPCEnvelope.reply(from: pong, requestID: probe.requestID)
                            if case let .success(payload) = reply.result,
                               (try? JSONCoding.decode(HelloResponse.self, from: payload)) != nil {
                                _ = waiter.finish(.failure(ApelinError(.timeout,
                                    "原生服务仍在线，但当前操作超时。请接回原任务或核对结果，未重发操作。")))
                            } else {
                                if waiter.finish(.failure(ApelinError(.unavailable,
                                    "原生服务存活探测失败，请接回原任务核对。",
                                    reason: .init(rawValue: "transportDisconnected")))) { self.dropped(connection) }
                            }
                        }
                        self.queue.asyncAfter(deadline: .now() + 2) {
                            guard once.claim(), !waiter.isFinished else { return }
                            if waiter.finish(.failure(ApelinError(.unavailable,
                                "原生通道未回应存活探测，准备重新连接。",
                                reason: .init(rawValue: "transportDisconnected")))) { self.dropped(connection) }
                        }
                    }
                }
                do {
                    guard let permit else {
                        throw MinisDevFailure(code: "permission_denied", message: "Development calls require a live runtime request permit.")
                    }
                    try permit.dispatch(request.operation, enqueue)
                } catch { _ = waiter.finish(.failure(error)) }
            }
        } onCancel: {
            // Cancels local observation immediately, not remote work, nor
            // another session's shared XPC connection. Late replies lose once.
            _ = waiter.finish(.failure(CancellationError()))
        }
    }

    // MARK: Connection

    private func connection() async -> xpc_connection_t? {
        await withCheckedContinuation { continuation in
            queue.async {
                switch self.state {
                case let .connected(connection):
                    continuation.resume(returning: connection)
                case .unprivileged:
                    // A later call may find a restarted daemon. Share one
                    // bounded ten-second hello with all concurrent callers.
                    self.state = .unknown
                    self.firstMiss = nil
                    fallthrough
                case .unknown:
                    self.ensureHello { continuation.resume(returning: $0) }
                }
            }
        }
    }

    /// On `queue`. Joins the hello in progress, or starts one.
    @objc private dynamic func ensureHello(_ completion: @escaping (xpc_connection_t?) -> Void) {
        helloWaiters.append(completion)
        guard helloWaiters.count == 1 else { return }
        attempt()
    }

    @objc private dynamic func finishHello(_ connection: xpc_connection_t?) {
        let waiters = helloWaiters
        helloWaiters = []
        waiters.forEach { $0(connection) }
    }

    @objc private dynamic func attempt() {
        if firstMiss == nil { firstMiss = Date() }
        guard let connection = AppProtocol.serviceName.withCString({
            // XPC_CONNECTION_MACH_SERVICE_PRIVILEGED: look up the root LaunchDaemon
            // in launchd's privileged/system namespace. flags=0 only searched the
            // app's user namespace, then the recovery path tried an unprivileged spawn.
            appCreateMachServiceConnection($0, queue, 2)
        }) else {
            traceHello("创建 XPC 连接失败")
            missed()
            return
        }
        xpc_connection_set_event_handler(connection) { [weak self] event in
            if xpc_get_type(event) == AppXPC.typeError {
                self?.dropped(connection)
            }
        }
        xpc_connection_activate(connection)

        let request = try! WireRequest(HelloRequest())
        let once = Once()
        xpc_connection_send_message_with_reply(
            connection,
            XPCEnvelope.message(for: request, descriptors: []),
            queue,
        ) { reply in
            guard once.claim() else { return }
            let (wireReply, _) = XPCEnvelope.reply(from: reply, requestID: request.requestID)
            if case let .success(payload) = wireReply.result,
               (try? JSONCoding.decode(HelloResponse.self, from: payload)) != nil
            {
                self.firstMiss = nil
                self.traceHello("收到有效 hello")
                self.state = .connected(connection)
                Task { @MainActor in SessionConnectionHealth.shared.nativeTransportChanged(true) }
                self.finishHello(connection)
            } else {
                if xpc_get_type(reply) == AppXPC.typeError {
                    switch app_xpc_error_kind(reply) {
                    case 0: self.traceHello("XPC 连接失效 (invalid)")
                    case 1: self.traceHello("XPC 连接中断 (interrupted)")
                    default: self.traceHello("XPC 其他错误")
                    }
                } else if case .success = wireReply.result {
                    self.traceHello("hello 响应解码失败")
                } else {
                    self.traceHello("hello 收到错误回复或无效信封")
                }
                xpc_connection_cancel(connection)
                self.missed()
            }
        }
        let left = max(0.1, Self.gracePeriod - (firstMiss.map { Date().timeIntervalSince($0) } ?? 0))
        queue.asyncAfter(deadline: .now() + min(5, left)) {
            guard once.claim() else { return }
            self.traceHello("等待 hello 回复超时")
            xpc_connection_cancel(connection)
            self.missed()
        }
    }

    @objc private dynamic func missed() {
        let first = firstMiss ?? Date()
        firstMiss = first
        guard Date().timeIntervalSince(first) < Self.gracePeriod else {
            state = .unprivileged
            finishHello(nil)
            return
        }
        queue.asyncAfter(deadline: .now() + Self.retryDelay) { self.attempt() }
    }

    /// On `queue`. The connection is gone; the next call says hello again.
    @objc private dynamic func dropped(_ connection: xpc_connection_t) {
        dispatchPrecondition(condition: .onQueue(queue))
        if case let .connected(current) = state, current === connection {
            xpc_connection_cancel(connection)
            state = .unknown
            Task { @MainActor in SessionConnectionHealth.shared.nativeTransportChanged(false) }
        }
    }
}

/// Reads an attach's wait from any request without knowing its type.
private struct WaitField: Decodable {
    var waitMilliseconds: Int?
}

private final class Once: @unchecked Sendable {
    private let lock = PthreadLock()
    @objc private dynamic var claimed = false

    @objc dynamic func claim() -> Bool {
        lock.withLock {
            defer { claimed = true }
            return !claimed
        }
    }
}


private final class DaemonReplyWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<(WireReply, [OwnedDescriptor]), Error>?
    private var continuation: CheckedContinuation<(WireReply, [OwnedDescriptor]), Error>?
    func install(_ next: CheckedContinuation<(WireReply, [OwnedDescriptor]), Error>) {
        lock.lock()
        if let result { lock.unlock(); next.resume(with: result) }
        else { continuation = next; lock.unlock() }
    }
    var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return result != nil }
    @discardableResult func finish(_ value: Result<(WireReply, [OwnedDescriptor]), Error>) -> Bool {
        lock.lock()
        guard result == nil else { lock.unlock(); return false }
        result = value
        let next = continuation; continuation = nil
        lock.unlock()
        next?.resume(with: value)
        return true
    }
}
