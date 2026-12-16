// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Darwin
import ApelinCore
import ApelinProtocol

struct MinisDevFailure: Error, @unchecked Sendable {
    let code: String
    let message: String
    var details: [String: Any] = [:]
}

enum MinisDevAccess {
    static let key = "developmentKit.cliEnabled"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: key) } // absent = false
}

enum MinisDevCall {
    @TaskLocal static var current: MinisDevRequest?
}

/// One offload invocation. Expiry and the actual XPC enqueue share a lock;
/// a timed-out/disabled call cannot sit on the main queue and mutate later.
/// Already-submitted remote work is NOT cancellable by XPC: report unknown,
/// never report a safe timeout or automatically retry it.
@objc(MinisDevRequest) public final class MinisDevRequest: NSObject, @unchecked Sendable {
    let id = UUID().uuidString.lowercased()
    let cli: Bool
    /// Captured on the issuing guest thread, never from mounted/global UI state.
    let fsContext: UInt64
    let sessionID: String?
    let caller: DevelopmentCaller
    private let lock = NSLock()
    private var ended = false
    private var invocationFinished = false
    private var recoveryActive = false
    private var recoveryChild: MinisDevRequest?
    private var invocationTask: Task<Void, Never>?
    private var submittedMutation = false
    private var approvedOperations: Set<String> = []
    let confirmationWindow = InteractionTiming.confirmationSeconds
    var lifetimeSeconds: TimeInterval { max(110, confirmationWindow + 50) }
    private let createdUptime = ProcessInfo.processInfo.systemUptime
    private var deadline: TimeInterval { createdUptime + lifetimeSeconds }
    @objc public var waitBoundSeconds: Double { lifetimeSeconds + 15 }
    private var callback: ((NSDictionary) -> Void)?

    init(cli: Bool, fsContext: UInt64 = 0, completion: ((NSDictionary) -> Void)? = nil) {
        self.cli = cli
        self.fsContext = fsContext
        let sid = cli ? MinisFsRouter.shared.sid(for: fsContext) : nil
        self.sessionID = sid
        if !cli { self.caller = .manualUser }
        else if fsContext != 0, let sid { self.caller = .chat(context: fsContext, sessionID: sid) }
        else { self.caller = .unscopedCLI }
        callback = completion
    }

    private func validateLocked() throws {
        guard !ended, ProcessInfo.processInfo.systemUptime < deadline else {
            throw MinisDevFailure(code: "timeout", message: "Request expired before dispatch; no further operation will be submitted.")
        }
        guard !cli || MinisDevAccess.enabled else {
            throw MinisDevFailure(code: "permission_denied", message: "minis-dev is disabled. Enable it manually in Development Center.")
        }
        guard caller != .unscopedCLI else {
            throw MinisDevFailure(code: "unscoped_caller", message: "minis-dev calls require a known issuing chat. Context 0/unknown callers are denied; schema remains available.")
        }
    }

    func check() throws {
        lock.lock(); defer { lock.unlock() }
        try Task.checkCancellation()
        try validateLocked()
    }

    /// Synchronous enqueue only. Never await, show UI, or block on a callback here.
    func dispatch(_ operation: AppOperation, _ enqueue: () -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        try Task.checkCancellation()
        try validateLocked()
        if DevelopmentOperations.mutates(operation) { submittedMutation = true }
        enqueue()
    }

    /// The store does bounded local POSIX I/O while holding this permit. Expiry
    /// cannot return before a local write that has already started completes.
    func local<T>(mutation: Bool, _ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        try Task.checkCancellation()
        try validateLocked()
        if mutation { submittedMutation = true }
        return try body()
    }

    func hasApproval(for operation: String) -> Bool {
        lock.lock(); defer { lock.unlock() }; return approvedOperations.contains(operation)
    }
    func recordApproval(for operation: String) {
        lock.lock(); defer { lock.unlock() }
        if !ended { approvedOperations.insert(operation) }
    }
    func inheritApprovals(from previous: MinisDevRequest) {
        // Runtime alone calls this while retrying the SAME operation+JSON;
        // neither schema nor model JSON can create or extend this receipt.
        guard caller == previous.caller, sessionID == previous.sessionID else { return }
        previous.lock.lock(); let snapshot = previous.approvedOperations; previous.lock.unlock()
        lock.lock(); approvedOperations = snapshot; lock.unlock()
    }
    var didSubmitMutation: Bool {
        lock.lock(); defer { lock.unlock() }; return submittedMutation
    }
    /// Retire this dispatch permit WITHOUT publishing an intermediate error
    /// as the final CLI answer. The invocation owner retains its callback.
    func retireAttempt() { lock.lock(); ended = true; lock.unlock() }
    func beginRecovery() { lock.lock(); recoveryActive = true; lock.unlock() }
    func followRecovery(_ next: MinisDevRequest) {
        lock.lock()
        let stopped = invocationFinished
        if !stopped { recoveryChild = next }
        lock.unlock()
        if stopped { next.expire() }
    }
    func installTask(_ task: Task<Void, Never>) {
        lock.lock()
        let stopped = invocationFinished
        if !stopped { invocationTask = task }
        lock.unlock()
        if stopped { task.cancel() }
    }
    @objc public var isRecovering: Bool {
        lock.lock(); defer { lock.unlock() }; return recoveryActive && !invocationFinished
    }
    /// Automatic deadline applies to the finite dispatch attempt, not to an
    /// already-retired invocation waiting for reconnection. Explicit stop still
    /// cancels the invocation and its current child immediately.
    func expireAttempt() { expire(onlyLiveAttempt: true) }
    func complete(_ envelope: NSDictionary) {
        lock.lock()
        guard !invocationFinished else { lock.unlock(); return }
        invocationFinished = true; ended = true; recoveryActive = false
        recoveryChild = nil; invocationTask = nil
        let completion = callback; callback = nil
        lock.unlock()
        completion?(envelope)
    }

    @objc public func expire() { expire(onlyLiveAttempt: false) }
    private func expire(onlyLiveAttempt: Bool) {
        lock.lock()
        guard !invocationFinished, !onlyLiveAttempt || (!ended && !recoveryActive) else { lock.unlock(); return }
        invocationFinished = true; ended = true; recoveryActive = false
        let child = recoveryChild; recoveryChild = nil
        let task = invocationTask; invocationTask = nil
        let unknown = submittedMutation || child?.didSubmitMutation == true
        let completion = callback; callback = nil
        lock.unlock()
        task?.cancel()
        child?.expire()
        let error = MinisDevFailure(
            code: unknown ? "outcome_unknown" : "timeout",
            message: unknown
                ? "A mutation was submitted or local file I/O began, but its outcome is unknown. Do not retry a mutation. Reconcile task/status/installation records or project file contents first."
                : "Request expired before any mutation was submitted; queued local work is invalidated."
        )
        completion?(DevelopmentRuntime.failure(error, requestID: id))
    }

    func envelope(for error: Error) -> NSDictionary {
        lock.lock(); let unknown = submittedMutation; lock.unlock()
        if unknown, error is CancellationError {
            return DevelopmentRuntime.failure(MinisDevFailure(code: "outcome_unknown",
                message: "本地等待已停止，但操作曾提交；远端结果需先核对，未自动重发。",
                details: ["do_not_retry": true]), requestID: id)
        }
        if unknown, let apelin = error as? ApelinError,
           [.timeout, .unavailable, .backendUnavailable].contains(apelin.code) {
            return DevelopmentRuntime.failure(MinisDevFailure(
                code: "outcome_unknown", message: apelin.message,
                details: ["upstream_code": apelin.code.rawValue, "do_not_retry": true]
            ), requestID: id)
        }
        return DevelopmentRuntime.failure(error, requestID: id)
    }
}

@objc(MinisDevBridge) public final class MinisDevBridge: NSObject {
    /// This entry is asynchronous. The ObjC handler waits ONLY on its guest
    /// worker thread; SwiftUI awaits the identical runtime without a semaphore.
    @objc(beginWithOperation:json:inputPath:fsContext:completion:)
    public static func begin(operation: String, json: String, inputPath: String?, fsContext: UInt64,
                      completion: @escaping (NSDictionary) -> Void) -> MinisDevRequest {
        let ticket = MinisDevRequest(cli: true, fsContext: fsContext, completion: completion)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + ticket.lifetimeSeconds) { ticket.expireAttempt() }
        let invocation = Task.detached {
            do {
                // toolchainSetup/sdkImport/transferImport/transferInspect and
                // sourceArchiveImport accept only their actual descriptor source.
                let owned = try DevelopmentNativeInput.open(inputPath, operation: operation, json: json, ticket: ticket)
                let envelope = await DevelopmentRuntime.shared.executeRecovering(
                    operation: operation, json: json, input: owned, ticket: ticket
                )
                ticket.complete(envelope)
            } catch { ticket.complete(ticket.envelope(for: error)) }
        }
        ticket.installTask(invocation)
        return ticket
    }
}
