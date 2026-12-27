// Compiled together with the production extension by verify_tool_count_compaction.py.
// No copied implementation: compactToolCountBoundaryIfNeeded and recovery run verbatim.
import Foundation

// Narrow substitutes for platform dependencies. Production modes, the raw
// turn window, the scheduler, and both failure paths are compiled verbatim.
enum Role { case assistant, user, compactDivider, systemInfo }
struct Block { let id = UUID(); var toolStatus: Int? = 1 }
struct FixtureRunMetrics {
    var baseline = Set<UUID>()
    mutating func resetToolCounts(baseline: Set<UUID>) { self.baseline = baseline }
}
typealias AssistantBlock = Block
final class Message {
    var id = UUID(); var role: Role; var blocks: [Block]
    var isQueued = false, isInternalBridge = false
    var isCompactedHistory = false; var error: String?
    init(_ role: Role, tools: Int = 0) { self.role = role; blocks = Array(repeating: Block(), count: tools) }
}
struct AgentMessage: Equatable {
    var role: Role, dbMessageId: String?
    var parts = ["reply"], isInterrupted = false
}
struct RawMessage {
    static func isLegacyBridgeRow(_ message: AgentMessage) -> Bool { message.parts == ["bridge"] }
}
struct CompactMarker {
    var id = UUID().uuidString, version = 2
    var firstKeptMessageId: String?, boundaryMessageId: String?, lastCompactedMessageId: String?
}
struct ModelEntry { var providerInstanceId = ""; var model = "" }
struct ProviderConfigStore {
    static let shared = Self()
    enum Kind { case openAI, openAIResponses, other }
    enum Credential { case oauth }
    var credentialType = Credential.oauth, customBaseURL: String?, providerType = Kind.other
    func instance(for id: String) -> Self? { nil }
}
struct ContextPolicy {
    let contextWindow: Int, isUserCap: Bool
    let compactThreshold = 100, exhaustedOnly = false
}
@MainActor final class UIApplication {
    enum State { case active, background }
    static let shared = UIApplication()
    var applicationState = State.active
}
struct SessionBadgeStore {
    enum Badge { case paused }
    static let shared = Self()
    func pushFront(_ badge: Badge, for sid: String) {}
}
func rows(_ turns: Int, offset: Int = 0) -> [AgentMessage] {
    var history = [AgentMessage]()
    for n in offset..<(offset + turns) {
        history.append(AgentMessage(role: .assistant, dbMessageId: "a\(n)"))
        history.append(AgentMessage(role: .user, dbMessageId: "r\(n)"))
    }
    return history
}
@MainActor final class AIChatViewModel {
    var chatRunMetrics = FixtureRunMetrics()
    var draftId: String?, dismissedToolCountDiagnostic: String?
    var agentHistory = rows(85)
    var compactTask: Task<Void, Never>?
    var lastCompactAttemptWasNoOp = false, compactProgressCommitted = false
    var compactEntryLocked = false, seamlessCompactionScheduled = false
    var appendDuringSummary = 0, noOp = false, contextTokens = 0
    static func isRealUserText(_ msg: AgentMessage) -> Bool { msg.role == .user && msg.parts == ["new prompt"] }
    func resolveCurrentEntry() -> ModelEntry? { ModelEntry() }
    func resolvedContextWindow(for model: String) -> (window: Int, isUserCap: Bool) { (128, false) }
    func measureOutboundContextTokens() -> Int { contextTokens }
    var messages = [Message(.user), Message(.assistant, tools: 30)]
    var sessionId: String? = UUID().uuidString
    var toolAutomationMode = ToolCountAutomationMode.compact85
    var toolCountCompactionSkipNotice: String?
    var lastCompactAttemptDiagnostic: String? = "fixture: provider HTTP 503 with complete reason"
    var lastCompactAttemptWasCancelled = false
    var toolCountManualCompactPending = false, toolContinuationPending = false
    var toolContinuationBusy = false, isCompacting = false, isHelper = false
    var isProcessing = true, userDidCancel = false, canResume = false
    var toolAutomationCountBase = 0
    var cachedLatestMarker: CompactMarker?
    var transientNotice: String?
    var compactCalls = 0, continuationCalls = 0, resumes = 0
    var succeed = false, cancelSummary = false
    var history: [AgentMessage] { agentHistory }
    var queuedPrompts = ["queued prompt"]
    enum Origin { case slashCommand }
    func compactBefore(_ id: UUID, allowDuringProcessing: Bool,
                       seamless: Bool = false, batch: CompactBatchBoundary? = nil) async {
        compactCalls += 1
        if seamless { await Task.yield() }
        if noOp { lastCompactAttemptWasNoOp = true; return }
        if cancelSummary { lastCompactAttemptWasCancelled = true; return }
        if let batch, succeed {
            agentHistory += rows(appendDuringSummary, offset: agentHistory.count / 2)
            cachedLatestMarker = CompactMarker(lastCompactedMessageId: batch.endID)
            compactProgressCommitted = true
        }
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
    @MainActor static func main() async throws {
        try await verifyReplyWindows()
        let vm = AIChatViewModel()
        let originalHistory = vm.history, queued = vm.queuedPrompts
        let originalIDs = vm.messages.map(\.id), sid = vm.sessionId
        verify(try await !vm.compactToolCountBoundaryIfNeeded())
        verify(vm.compactCalls == 1 && vm.continuationCalls == 0)
        verify(vm.toolCountAutomaticCompactionSuppressed)
        verify(vm.toolAutomationMode == .compact85)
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

        vm.setToolAutomationMode(.compact85)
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
        continuation.agentHistory = rows(300)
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
        let cancelledTaskVM = AIChatViewModel()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await cancelledTaskVM.compactToolCountBoundaryIfNeeded()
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

@MainActor func verifyReplyWindows() async throws {
    let vm = AIChatViewModel()
    vm.messages = [Message(.user), Message(.assistant, tools: 100)]
    vm.agentHistory = rows(50)
    verify(vm.modelReplyTurnCount == 50 && vm.totalToolCount == 100)
    verify(try await !vm.compactToolCountBoundaryIfNeeded())
    vm.agentHistory = rows(84)
    vm.agentHistory += [AgentMessage(role: .assistant, dbMessageId: "b", parts: ["bridge"]),
                        AgentMessage(role: .assistant, dbMessageId: "empty", parts: []),
                        AgentMessage(role: .assistant, dbMessageId: "interrupted", isInterrupted: true)]
    verify(vm.modelReplyTurnCount == 84)
    verify(vm.skippedModelReplyTurns == 3)
    verify(vm.cumulativeReplyTurnCount == 84)
    verify(try await !vm.compactToolCountBoundaryIfNeeded())
    verify(vm.compactCalls == 0)
    vm.agentHistory = rows(85)
    vm.agentHistory.append(AgentMessage(role: .user, dbMessageId: "prompt", parts: ["new prompt"]))
    verify(try await !vm.compactToolCountBoundaryIfNeeded(), "never compact a fresh unanswered prompt")
    vm.agentHistory.removeLast()
    vm.agentHistory[vm.agentHistory.count - 1].dbMessageId = nil
    verify(try await !vm.compactToolCountBoundaryIfNeeded(), "do not split a tool from its pending result")
    verify(vm.compactCalls == 0)
    vm.agentHistory = rows(85)
    vm.succeed = true
    vm.appendDuringSummary = 3
    ToolCountAutomationMode.setSeamless(true, scope: vm.automationScope)
    for pass in 1...3 {
        verify(vm.modelReplyTurnCount == 85)
        let expected = vm.agentHistory.last!.dbMessageId
        verify(try await !vm.compactToolCountBoundaryIfNeeded(), "must not block the loop")
        guard let task = vm.compactTask else { preconditionFailure("not scheduled") }
        await task.value
        verify(vm.compactCalls == pass && vm.cachedLatestMarker?.lastCompactedMessageId == expected)
        verify(vm.modelReplyTurnCount == 3, "post-snapshot replies belong to the next batch")
        verify(!vm.seamlessCompactionScheduled && vm.compactTask == nil)
        verify(try await !vm.compactToolCountBoundaryIfNeeded())
        vm.agentHistory += rows(82, offset: vm.agentHistory.count / 2)
    }
    let reload = AIChatViewModel()
    reload.agentHistory = vm.agentHistory
    reload.cachedLatestMarker = vm.cachedLatestMarker
    verify(reload.modelReplyTurnCount == 85)
    reload.cachedLatestMarker = nil
    verify(reload.modelReplyTurnCount == 340)
    reload.cachedLatestMarker = CompactMarker(version: 1, firstKeptMessageId: "a338")
    verify(reload.modelReplyTurnCount == 2)
    reload.cachedLatestMarker = CompactMarker(lastCompactedMessageId: "missing")
    verify(reload.modelReplyTurnCount == nil)
    verify(try await !reload.compactToolCountBoundaryIfNeeded())
    let fail = AIChatViewModel()
    ToolCountAutomationMode.setSeamless(true, scope: fail.automationScope)
    verify(try await !fail.compactToolCountBoundaryIfNeeded())
    await fail.compactTask?.value
    verify(!fail.toolCountAutomaticCompactionSuppressed && fail.modelReplyTurnCount == 85)
    verify(ToolCountAutomationMode.seamlessFallback(scope: fail.automationScope),
           "failed seamless attempt falls back to blocking; it must not suppress automatic compression")
    fail.dismissToolCountCompactionNotice()
    verify(fail.toolCountCompactionStatusNotice == nil)
    verify(fail.compactionSettingsDiagnostic?.contains("503") == true)
    fail.setToolAutomationMode(.compact85)
    fail.noOp = true
    verify(try await !fail.compactToolCountBoundaryIfNeeded())
    await fail.compactTask?.value
    verify(!fail.toolCountAutomaticCompactionSuppressed && fail.modelReplyTurnCount == 85)
    let capacity = AIChatViewModel()
    capacity.toolAutomationMode = .off; capacity.agentHistory = rows(3)
    capacity.contextTokens = 100; capacity.succeed = true
    verify(try await capacity.compactToolCountBoundaryIfNeeded())
    verify(capacity.modelReplyTurnCount == 0)
    verify(try await !capacity.compactToolCountBoundaryIfNeeded())
    print("PASS: real trigger at 85, three seamless passes, 3 new turns, reload, legacy, undo, diagnostics, no-op and context")
}
