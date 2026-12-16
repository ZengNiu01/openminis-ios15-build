// Compiled together with the production extension by verify_tool_count_compaction.py.
// No copied implementation: compactToolCountBoundaryIfNeeded and recovery run verbatim.
import Foundation

@propertyWrapper struct Published<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
enum Role { case assistant, user, compactDivider, systemInfo }
struct Block { var toolStatus: Int? = 1 }
final class Message {
    var id = UUID(); var role: Role; var blocks: [Block]
    var isCompactedHistory = false; var error: String?
    init(_ role: Role, tools: Int = 0) { self.role = role; blocks = Array(repeating: Block(), count: tools) }
}
struct Marker { var id: String }
enum ToolCountAutomationMode: String {
    case off, compact30, continue300
    var threshold: Int? { self == .off ? nil : (self == .compact30 ? 30 : 300) }
    var continuesInNewSession: Bool { self == .continue300 }
    var title: String { rawValue }
}
final class AIChatViewModel {
    var messages = [Message(.user), Message(.assistant, tools: 30)]
    var sessionId: String? = UUID().uuidString
    var toolAutomationMode = ToolCountAutomationMode.compact30
    var toolCountCompactionSkipNotice: String?
    var lastCompactAttemptDiagnostic: String? = "fixture: provider HTTP 503 with complete reason"
    var lastCompactAttemptWasCancelled = false
    var toolCountManualCompactPending = false, toolContinuationPending = false
    var toolContinuationBusy = false, isCompacting = false, isHelper = false
    var isProcessing = true, userDidCancel = false, canResume = false
    var toolAutomationCountBase = 0
    var cachedLatestMarker: Marker?
    var transientNotice: String?
    var compactCalls = 0, continuationCalls = 0, resumes = 0
    var succeed = false, cancelSummary = false
    var history = ["assistant tool_use id=done", "user tool_result id=done"]
    var queuedPrompts = ["queued prompt"]
    enum Origin { case slashCommand }
    func compactBefore(_ id: UUID, allowDuringProcessing: Bool) async {
        compactCalls += 1
        if succeed { cachedLatestMarker = Marker(id: UUID().uuidString) }
        if cancelSummary { lastCompactAttemptWasCancelled = true }
    }
    func continueToolTaskInNewSession(mode: ToolCountAutomationMode) async throws { continuationCalls += 1 }
    func startCompactTask(origin: Origin, _ body: @escaping () async -> Void) {}
    func appendSystemInfo(_ text: String, icon: String) {}
    func compactAll() {}
    func settlePendingStop(before: String) {}
    func clearCompactStatusRows() { messages.removeAll { $0.role == .systemInfo } }
    func resume() { resumes += 1; canResume = false; isProcessing = true }
}

func verify(_ value: Bool, _ message: String = "fixture assertion failed") {
    precondition(value, message)
}

@main struct Tests {
    static func main() async throws {
        let vm = AIChatViewModel()
        let originalHistory = vm.history, queued = vm.queuedPrompts
        let originalIDs = vm.messages.map(\.id), sid = vm.sessionId
        verify(try await !vm.compactToolCountBoundaryIfNeeded())
        verify(vm.compactCalls == 1 && vm.continuationCalls == 0)
        verify(vm.toolCountAutomaticCompactionSuppressed)
        verify(vm.toolAutomationMode == .compact30)
        verify(vm.toolCountCompactionSkipNotice?.contains("HTTP 503 with complete reason") == true)
        for _ in 0..<100 { verify(try await !vm.compactToolCountBoundaryIfNeeded()) }
        verify(vm.compactCalls == 1, "Failure must not loop on every boundary")
        verify(vm.history == originalHistory && vm.queuedPrompts == queued)
        verify(vm.messages.map(\.id) == originalIDs && vm.sessionId == sid)
        verify(vm.cachedLatestMarker == nil && !vm.toolContinuationBusy)

        // A reopened VM for the same session stays suppressed; a new session does not.
        let reopened = AIChatViewModel(); reopened.sessionId = sid
        verify(try await !reopened.compactToolCountBoundaryIfNeeded())
        verify(reopened.compactCalls == 0)
        verify(reopened.toolCountCompactionStatusNotice?.contains("HTTP 503 with complete reason") == true)
        let fresh = AIChatViewModel()
        verify(!fresh.toolCountAutomaticCompactionSuppressed)

        vm.setToolAutomationMode(.compact30)
        vm.succeed = true
        verify(try await vm.compactToolCountBoundaryIfNeeded())
        verify(!vm.toolCountAutomaticCompactionSuppressed && vm.toolCountCompactionSkipNotice == nil)
        verify(vm.cachedLatestMarker != nil)

        // Explicit manual action bypasses suppression but a new failure suppresses again.
        vm.succeed = false; vm.toolCountAutomaticCompactionSuppressed = true
        vm.toolCountManualCompactPending = true
        verify(try await !vm.compactToolCountBoundaryIfNeeded())
        verify(!vm.toolCountManualCompactPending && vm.toolCountAutomaticCompactionSuppressed)

        let continuation = AIChatViewModel()
        continuation.toolAutomationMode = .continue300
        continuation.messages.last!.blocks = Array(repeating: Block(), count: 300)
        verify(try await !continuation.compactToolCountBoundaryIfNeeded())
        verify(continuation.continuationCalls == 0 && !continuation.toolContinuationBusy)
        continuation.resetToolCountCompactionSuppression(); continuation.succeed = true
        verify(try await continuation.compactToolCountBoundaryIfNeeded())
        verify(continuation.continuationCalls == 1)

        let cancelled = AIChatViewModel(); cancelled.cancelSummary = true
        do { _ = try await cancelled.compactToolCountBoundaryIfNeeded(); preconditionFailure("Must stop") }
        catch is CancellationError {}
        verify(!cancelled.toolCountAutomaticCompactionSuppressed)
        let stopped = AIChatViewModel(); stopped.userDidCancel = true
        do { _ = try await stopped.compactToolCountBoundaryIfNeeded(); preconditionFailure("Must stop") }
        catch is CancellationError {}
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await AIChatViewModel().compactToolCountBoundaryIfNeeded()
        }
        do { _ = try await task.value; preconditionFailure("Task cancellation must stop") }
        catch is CancellationError {}

        let legacy = AIChatViewModel(); legacy.isProcessing = false
        legacy.messages.last!.error = "Error Domain=Minis.ToolCountCompaction Code=1 压缩未完成，会话已暂停"
        legacy.messages.append(Message(.systemInfo))
        legacy.recoverLegacyToolCountCompactionFailure()
        verify(legacy.resumes == 1 && legacy.history == originalHistory)
        verify(legacy.toolCountAutomaticCompactionSuppressed)
        verify(!AIChatViewModel.isLegacyToolCountCompactionError("provider HTTP 500"))
        verify(!AIChatViewModel.isLegacyToolCountCompactionError("Minis.ToolCountCompaction Code=2"))
        verify(!AIChatViewModel.isLegacyToolCountCompactionError("Minis.ToolCountCompaction Code=10"))
        let oldNonTail = AIChatViewModel(); oldNonTail.isProcessing = false
        oldNonTail.messages.last!.error = "Minis.ToolCountCompaction Code=1"
        oldNonTail.messages.append(Message(.user))
        oldNonTail.recoverLegacyToolCountCompactionFailure()
        verify(oldNonTail.resumes == 0, "Never truncate or replay a later user turn")
        print("PASS: production boundary failure, suppression, reset, continuation, cancellation and legacy recovery fixtures")
    }
}
