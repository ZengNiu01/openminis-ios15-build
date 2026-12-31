// Compiled together with the production extension by verify_tool_count_compaction.py.
// No copied implementation: compactToolCountBoundaryIfNeeded and recovery run verbatim.
import Foundation

// Narrow substitutes for platform dependencies. Production modes, the raw
// turn window, the scheduler, and both failure paths are compiled verbatim.
enum Role { case assistant, user, compactDivider, systemInfo }
enum FileToolIO { struct LineChanges { let addedLines, removedLines: Int } }
final class Block {
    enum Kind { case fileWriteTool, fileEditTool, shellTool, delegateTool, memoryTool, other }
    enum Status { case streaming, running, success, failed, cancelled }
    let id = UUID(), kind = Kind.other
    var toolUseId: String?
    var toolStatus: Status? = .success
    var previewSourceRowID: String?
}
typealias AssistantBlock = Block
final class Message {
    var content = ""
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
    var chatRunMetrics = ChatRunStatusMetrics()
    var lastCompactAttemptWasTransient = false
    var seamlessRecovery = SeamlessRecovery()
    var receivedOutputRunID = UUID()
    var draftId: String?, dismissedToolCountDiagnostic: String?
    var agentHistory = rows(65)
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
    var projectSettingsScope: String { ToolCountAutomationMode.projectScope(sessionId) }
    var toolAutomationMode = ToolCountAutomationMode.compact65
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
    var seamlessCalls = 0
    var drainAfterSeamless = false, idleDrains = 0
    func startDrainIfIdle(reason: String) {
        if !isProcessing && !isCompacting && !queuedPrompts.isEmpty { idleDrains += 1 }
    }
    var succeed = false, cancelSummary = false
    var history: [AgentMessage] { agentHistory }
    var queuedPrompts = ["queued prompt"]
    enum Origin { case slashCommand }
    func compactBefore(_ id: UUID, allowDuringProcessing: Bool,
                       seamless: Bool = false, batch: CompactBatchBoundary? = nil,
                       seamlessToolPreviewIDs: Set<UUID>? = nil) async {
        compactCalls += 1
        if seamless { seamlessCalls += 1; await Task.yield() }
        if noOp { lastCompactAttemptWasNoOp = true; return }
        if cancelSummary { lastCompactAttemptWasCancelled = true; return }
        if let batch, succeed {
            agentHistory += rows(appendDuringSummary, offset: agentHistory.count / 2)
            cachedLatestMarker = CompactMarker(lastCompactedMessageId: batch.endID)
            compactProgressCommitted = true
        }
    }
    func continueToolTaskInNewSession(mode: ToolCountAutomationMode) async throws { continuationCalls += 1 }
    func startCompactTask(origin: Origin, _ body: @escaping @MainActor () async -> Void) {
        compactTask = Task { @MainActor in await body() }
    }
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
        verifyProjectPreferences()
        try await verifyReplyWindows()
        try await verifyRecoveryAndPreview()
        let vm = AIChatViewModel()
        let originalHistory = vm.history, queued = vm.queuedPrompts
        let originalIDs = vm.messages.map(\.id), sid = vm.sessionId
        verify(try await !vm.compactToolCountBoundaryIfNeeded())
        verify(vm.compactCalls == 1 && vm.continuationCalls == 0)
        verify(vm.toolCountAutomaticCompactionSuppressed)
        verify(vm.toolAutomationMode == .compact65)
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

        vm.setToolAutomationMode(.compact65)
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

        // A manual request queued while processing must still use seamless mode.
        let manualSeamless = AIChatViewModel()
        manualSeamless.toolAutomationMode = .off
        ToolCountAutomationMode.setSeamless(true, scope: manualSeamless.projectSettingsScope, sessionScope: manualSeamless.automationScope)
        manualSeamless.succeed = true
        manualSeamless.appendDuringSummary = 1
        manualSeamless.requestToolbarCompaction()
        manualSeamless.requestToolbarCompaction()
        manualSeamless.requestToolContinuation()
        verify(manualSeamless.toolCountManualCompactPending && !manualSeamless.toolContinuationPending)
        verify(manualSeamless.compactCalls == 0 && manualSeamless.compactTask == nil)
        let manualEnd = manualSeamless.agentHistory.last!.dbMessageId
        verify(try await !manualSeamless.compactToolCountBoundaryIfNeeded(),
               "manual seamless compaction must not block the running loop")
        guard let scheduled = manualSeamless.compactTask else { preconditionFailure("not scheduled") }
        verify(manualSeamless.seamlessCompactionScheduled && !manualSeamless.toolBoundaryRequestPending)
        manualSeamless.requestToolbarCompaction()
        verify(!manualSeamless.toolBoundaryRequestPending)
        await scheduled.value
        verify(manualSeamless.seamlessCalls == 1 && manualSeamless.compactTask == nil)
        verify(manualSeamless.modelReplyTurnCount == 1, "keep post-snapshot replies")
        verify(manualSeamless.compactCalls == 1 && manualSeamless.continuationCalls == 0)
        verify(manualSeamless.cachedLatestMarker?.lastCompactedMessageId == manualEnd)
        verify(!manualSeamless.seamlessCompactionScheduled && !manualSeamless.toolCountAutomaticCompactionSuppressed)
        verify(!ToolCountAutomationMode.seamlessFallback(scope: manualSeamless.automationScope))

        let manualFallback = AIChatViewModel()
        manualFallback.toolAutomationMode = .off
        ToolCountAutomationMode.setSeamless(true, scope: manualFallback.projectSettingsScope, sessionScope: manualFallback.automationScope)
        ToolCountAutomationMode.setSeamlessFallback(true, scope: manualFallback.automationScope)
        manualFallback.succeed = true
        manualFallback.requestToolbarCompaction()
        verify(try await manualFallback.compactToolCountBoundaryIfNeeded())
        verify(manualFallback.seamlessCalls == 0 && !manualFallback.toolBoundaryRequestPending)
        verify(manualFallback.compactTask == nil && manualFallback.compactCalls == 1,
               "an explicit seamless fallback must remain blocking")

        let disabled = AIChatViewModel()
        disabled.toolAutomationMode = .off
        disabled.succeed = true
        disabled.requestToolbarCompaction()
        verify(try await disabled.compactToolCountBoundaryIfNeeded())
        verify(disabled.seamlessCalls == 0 && disabled.compactCalls == 1 && disabled.compactTask == nil)

        let handoff = AIChatViewModel()
        handoff.toolAutomationMode = .off
        handoff.succeed = true
        ToolCountAutomationMode.setSeamless(true, scope: handoff.projectSettingsScope, sessionScope: handoff.automationScope)
        handoff.requestToolContinuation()
        handoff.requestToolbarCompaction()
        verify(handoff.toolContinuationPending && !handoff.toolCountManualCompactPending)
        verify(try await handoff.compactToolCountBoundaryIfNeeded())
        verify(handoff.seamlessCalls == 0 && handoff.continuationCalls == 1 && handoff.compactTask == nil)

        let retry = AIChatViewModel()
        retry.toolAutomationMode = .continue300
        retry.succeed = true
        ToolCountAutomationMode.setSeamless(true, scope: retry.projectSettingsScope, sessionScope: retry.automationScope)
        retry.requestToolbarCompaction()
        retry.clearQueuedToolCompactionRequests()
        verify(try await !retry.compactToolCountBoundaryIfNeeded())
        verify(!retry.toolBoundaryRequestPending && retry.compactTask == nil && retry.compactCalls == 0)
        retry.requestToolbarCompaction()
        verify(try await !retry.compactToolCountBoundaryIfNeeded())
        await retry.compactTask?.value
        verify(retry.seamlessCalls == 1 && retry.continuationCalls == 0)

        let idle = AIChatViewModel()
        idle.isProcessing = false
        idle.agentHistory = []
        idle.requestToolContinuation()
        await idle.compactTask?.value
        verify(!idle.toolBoundaryRequestPending && idle.compactTask == nil && idle.continuationCalls == 0)

        let late = AIChatViewModel()
        late.succeed = true
        ToolCountAutomationMode.setSeamless(true, scope: late.projectSettingsScope, sessionScope: late.automationScope)
        late.requestToolbarCompaction()
        verify(try await !late.compactToolCountBoundaryIfNeeded())
        late.isProcessing = false
        late.drainAfterSeamless = true
        await late.compactTask?.value
        verify(late.idleDrains == 1 && !late.drainAfterSeamless)
        verify(manualSeamless.idleDrains == 0)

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

@MainActor func verifyProjectPreferences() {
    typealias M = ToolCountAutomationMode
    typealias P = ChatSurfacePreferences
    let d = UserDefaults.standard, tag = UUID().uuidString
    let a = M.projectScope(tag), anotherA = M.projectScope(tag), b = M.projectScope(tag + "-other")
    let sid = tag + "-session", sibling = tag + "-sibling"
    defer {
        for key in d.dictionaryRepresentation().keys where key.contains(tag) { d.removeObject(forKey: key) }
    }
    verify(a == anotherA && a != b && a != M.projectScope(nil))
    verify(M.allCases == [.off, .custom, .compact65, .compact300, .continue300, .continue500, .continue700])
    for turns in [85, 90, 200] {
        d.set("compact\(turns)", forKey: M.modeKey(scope: sid))
        let scope = M.projectScope(tag + "-\(turns)")
        M.migrateIfNeeded(scope: scope, currentID: sid) { [] }
        verify(M.stored(scope: scope) == .compact65 && d.string(forKey: M.modeKey(scope: scope)) == "compact65")
        M.setCustomThreshold(turns, scope: scope)
        verify(M.custom.threshold(scope: scope) == turns)
    }
    d.set("custom", forKey: M.modeKey(scope: sid))
    d.set(90, forKey: M.customThresholdKey(scope: sid))
    d.set(true, forKey: M.seamlessKey(scope: sid))
    M.migrateIfNeeded(scope: a, currentID: tag + "-draft") { [sid] }
    verify(M.stored(scope: anotherA) == .custom && M.customThreshold(scope: anotherA) == 90)
    verify(M.seamless(scope: anotherA) && !M.seamless(scope: b))
    M.setCustomThreshold(200, scope: a)
    M.migrateIfNeeded(scope: anotherA, currentID: sid) { [sibling] }
    verify(M.customThreshold(scope: anotherA) == 200 && M.stored(scope: b) == .off)
    M.setSeamlessFallback(true, scope: sid)
    M.setSeamlessFallback(true, scope: sibling)
    M.setSeamless(true, scope: a, sessionScope: sid)
    verify(!M.seamlessFallback(scope: sid) && M.seamlessFallback(scope: sibling))
    P.setContextProgressLimit(150_000, scope: a)
    P.setContextProgressLimit(200_000, scope: b)
    verify(P.contextProgressLimit(scope: anotherA) == 150_000)
    verify(P.effectiveContextProgressLimit(native: 128_000, scope: a).limit == 128_000)
    verify(P.effectiveContextProgressLimit(native: 150_000, scope: a).isUserCap)
    P.setContextProgressLimit(nil, scope: a)
    verify(P.contextProgressLimit(scope: a) == 0 && P.contextProgressLimit(scope: b) == 200_000)
    print("PASS: project migration, preset/custom separation, shared caps, local fallback")
}

@MainActor func verifyReplyWindows() async throws {
    let vm = AIChatViewModel()
    vm.messages = [Message(.user), Message(.assistant, tools: 100)]
    vm.agentHistory = rows(50)
    verify(vm.modelReplyTurnCount == 50 && vm.totalToolCount == 100)
    verify(try await !vm.compactToolCountBoundaryIfNeeded())
    vm.agentHistory = rows(64)
    vm.agentHistory += [AgentMessage(role: .assistant, dbMessageId: "b", parts: ["bridge"]),
                        AgentMessage(role: .assistant, dbMessageId: "empty", parts: []),
                        AgentMessage(role: .assistant, dbMessageId: "interrupted", isInterrupted: true)]
    verify(vm.modelReplyTurnCount == 64)
    verify(vm.skippedModelReplyTurns == 3)
    verify(vm.cumulativeReplyTurnCount == 64)
    verify(try await !vm.compactToolCountBoundaryIfNeeded())
    verify(vm.compactCalls == 0)
    vm.agentHistory = rows(65)
    vm.agentHistory.append(AgentMessage(role: .user, dbMessageId: "prompt", parts: ["new prompt"]))
    verify(try await !vm.compactToolCountBoundaryIfNeeded(), "never compact a fresh unanswered prompt")
    vm.agentHistory.removeLast()
    vm.agentHistory[vm.agentHistory.count - 1].dbMessageId = nil
    verify(try await !vm.compactToolCountBoundaryIfNeeded(), "do not split a tool from its pending result")
    verify(vm.compactCalls == 0)
    vm.agentHistory = rows(65)
    vm.succeed = true
    vm.appendDuringSummary = 3
    ToolCountAutomationMode.setSeamless(true, scope: vm.projectSettingsScope, sessionScope: vm.automationScope)
    for pass in 1...3 {
        verify(vm.modelReplyTurnCount == 65)
        let expected = vm.agentHistory.last!.dbMessageId
        verify(try await !vm.compactToolCountBoundaryIfNeeded(), "must not block the loop")
        guard let task = vm.compactTask else { preconditionFailure("not scheduled") }
        await task.value
        verify(vm.compactCalls == pass && vm.cachedLatestMarker?.lastCompactedMessageId == expected)
        verify(vm.modelReplyTurnCount == 3, "post-snapshot replies belong to the next batch")
        verify(!vm.seamlessCompactionScheduled && vm.compactTask == nil)
        verify(try await !vm.compactToolCountBoundaryIfNeeded())
        vm.agentHistory += rows(62, offset: vm.agentHistory.count / 2)
    }
    let reload = AIChatViewModel()
    reload.agentHistory = vm.agentHistory
    reload.cachedLatestMarker = vm.cachedLatestMarker
    verify(reload.modelReplyTurnCount == 65)
    reload.cachedLatestMarker = nil
    verify(reload.modelReplyTurnCount == 260)
    reload.cachedLatestMarker = CompactMarker(version: 1, firstKeptMessageId: "a258")
    verify(reload.modelReplyTurnCount == 2)
    reload.cachedLatestMarker = CompactMarker(lastCompactedMessageId: "missing")
    verify(reload.modelReplyTurnCount == nil)
    verify(try await !reload.compactToolCountBoundaryIfNeeded())
    let fail = AIChatViewModel()
    ToolCountAutomationMode.setSeamless(true, scope: fail.projectSettingsScope, sessionScope: fail.automationScope)
    verify(try await !fail.compactToolCountBoundaryIfNeeded())
    await fail.compactTask?.value
    verify(!fail.toolCountAutomaticCompactionSuppressed && fail.modelReplyTurnCount == 65)
    verify(ToolCountAutomationMode.seamlessFallback(scope: fail.automationScope),
           "failed seamless attempt falls back to blocking; it must not suppress automatic compression")
    fail.dismissToolCountCompactionNotice()
    verify(fail.toolCountCompactionStatusNotice == nil)
    verify(fail.compactionSettingsDiagnostic?.contains("503") == true)
    fail.setToolAutomationMode(.compact65)
    fail.noOp = true
    verify(try await !fail.compactToolCountBoundaryIfNeeded())
    await fail.compactTask?.value
    verify(!fail.toolCountAutomaticCompactionSuppressed && fail.modelReplyTurnCount == 65)
    let capacity = AIChatViewModel()
    capacity.toolAutomationMode = .off; capacity.agentHistory = rows(3)
    capacity.contextTokens = 100; capacity.succeed = true
    verify(try await capacity.compactToolCountBoundaryIfNeeded())
    verify(capacity.modelReplyTurnCount == 0)
    verify(try await !capacity.compactToolCountBoundaryIfNeeded())
    print("PASS: real trigger at 65, three seamless passes, 3 new turns, reload, legacy, undo, diagnostics, no-op and context")
}

@MainActor func verifyRecoveryAndPreview() async throws {
    typealias Mode = ToolCountAutomationMode
    let vm = AIChatViewModel(), defaults = UserDefaults.standard
    let scope = vm.automationScope, key = Mode.seamlessFallbackKey(scope: scope)
    let previousHistory = vm.history
    defaults.set(true, forKey: key)
    vm.recoverLegacySeamlessFallback()
    verify(defaults.bool(forKey: key) && !Mode.seamless(scope: vm.projectSettingsScope))
    defaults.set(true, forKey: Mode.seamlessKey(scope: vm.projectSettingsScope))
    vm.toolCountAutomaticCompactionSuppressed = true
    defaults.set("HTTP 502 <html>secret</html>\nMinis.LLMError.transientError(message: hidden)\nUserInfo: hidden",
                 forKey: "toolAutomation.skipDiagnostic.\(scope)")
    verify(vm.compactionSettingsDiagnostic?.contains("secret") == false)
    vm.lastCompactAttemptWasTransient = true
    verify(try await !vm.compactToolCountBoundaryIfNeeded())
    await vm.compactTask?.value
    verify(vm.seamlessCalls == 1 && !defaults.bool(forKey: key) && !Mode.seamlessFallback(scope: scope))
    verify(vm.history == previousHistory && !vm.toolCountAutomaticCompactionSuppressed)
    verify(try await !vm.compactToolCountBoundaryIfNeeded())
    verify(vm.compactCalls == 1, "must not replay the failed batch")
    let run = UUID(), batch = CompactBatchBoundary(sessionID: scope, previousMarkerID: nil, endID: "1")
    let next = CompactBatchBoundary(sessionID: scope, previousMarkerID: nil, endID: "2")
    var gate = SeamlessRecovery()
    gate.record(batch, run: run, now: 100)
    verify(!gate.allows(batch, run: run, now: 500) && !gate.allows(next, run: run, now: 114))
    verify(gate.allows(next, run: run, now: 115))
    gate.record(next, run: run, now: 116)
    verify(!gate.allows(batch, run: run, now: 500) && gate.allows(batch, run: UUID(), now: 500))
    vm.lastCompactAttemptWasTransient = false
    vm.succeed = true
    vm.toolCountManualCompactPending = true
    verify(try await !vm.compactToolCountBoundaryIfNeeded())
    await vm.compactTask?.value
    verify(vm.seamlessCalls == 2 && vm.compactProgressCommitted)
    let failure = CompactFailure(LLMError.transientError(message: String(repeating: "<html>secret", count: 500), statusCode: 502))
    verify(failure.temporary && !failure.cancelled && failure.reason.contains("HTTP 502"))
    verify(!failure.reason.contains("secret") && failure.reason.count < 100)
    verify(CompactFailure(LLMError.cancelled).cancelled)
    verify(!CompactFailure(LLMError.invalidAPIKey()).temporary)
    var metrics = ChatRunStatusMetrics()
    for pass in 0..<3 {
        let raw = "covered-\(pass)"
        let old = (0..<192).map { _ in Block() }
        let pending = Block(), arrived = Block(), rebuilt = Block()
        pending.toolStatus = .streaming
        rebuilt.previewSourceRowID = raw
        rebuilt.toolUseId = "reused"
        arrived.toolUseId = "reused"
        let launch = Set((old + [pending]).map(\.id))
        let visible = old + [pending, arrived, rebuilt]
        verify(old.allSatisfy { metrics.showsPreview($0, inHistory: false) })
        _ = metrics.commitPreviewWindow(visible, coveredRows: [raw], launchIDs: launch)
        verify(visible.filter { metrics.showsPreview($0, inHistory: true) }.map(\.id) == [pending.id, arrived.id])
        pending.toolStatus = .success
        verify(visible.filter { metrics.showsPreview($0, inHistory: true) }.map(\.id) == [arrived.id])
        let reloaded = Block(); reloaded.previewSourceRowID = raw
        verify(!metrics.showsPreview(reloaded, inHistory: false))
        _ = metrics.commitPreviewWindow([arrived], coveredRows: [raw], launchIDs: [arrived.id])
        verify(!metrics.showsPreview(arrived, inHistory: false))
        metrics.resetPreviewWindow()
        verify(metrics.showsPreview(reloaded, inHistory: false))
    }
    print("PASS: legacy opt-in, HTTP 502 and bounded recovery, three 192-tool batches, rebuilds and late completions")
}
