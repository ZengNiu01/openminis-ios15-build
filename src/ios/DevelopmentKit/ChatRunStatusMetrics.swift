import Foundation

/// UI-independent values. nil means evidence is unavailable, never a fabricated zero.
struct ChatRunStatusSnapshot: Equatable {
    enum State: String, Equatable {
        case working, waitingForConfirmation, reconnecting, failed, idle
        case building, installing, preparing, nativeRunning, respringing, compacting, transferring
        /// The transcript is quiet but child agents are still running: not idle.
        case childrenRunning
        /// Terminal results of the last native task; they stay until the next
        /// task starts, so "构建中" does not fall straight back to "空闲".
        case built, installed
    }
    struct CodeChanges: Equatable {
        let addedLines: Int
        let removedLines: Int
    }
    let state: State
    /// Terminal includes success, failure and cancellation; this is completion, not success rate.
    let completedTools: Int
    let totalTools: Int
    /// Ring 1: context occupancy; ring 2: this run's terminal tools / discovered tools.
    let contextFraction: Double?
    let toolCompletionFraction: Double?
    let codeChanges: CodeChanges?
    let outputTokensPerSecond: Double?
    let outputSpeedIsEstimated: Bool
    let outputTokens: Int?
    /// Seconds since this run started; nil when there is no trustworthy clock.
    let elapsed: TimeInterval?
    /// Pending badge count, excluding completed child reports awaiting delivery.
    let queuedPrompts: Int
    /// When the open question expires, so the strip can count down.
    let awaitingDeadline: Date?

    // Stable strip-facing names; longer names above document their meaning.
    var stateKind: State { state }
    var stateTitle: String {
        switch state {
        case .working: return "工作中"
        case .waitingForConfirmation: return "等待确认"
        case .reconnecting: return "连接恢复中"
        case .failed: return "失败"
        case .idle: return "空闲"
        case .building: return "构建中"
        case .installing: return "安装中"
        case .preparing: return "准备中"
        case .nativeRunning: return "原生命令中"
        case .respringing: return "注销中"
        case .compacting: return "压缩中"
        case .transferring: return "传输中"
        case .childrenRunning: return "子代理运行中"
        case .built: return "已构建"
        case .installed: return "已安装"
        }
    }
    var toolFraction: Double? { toolCompletionFraction }
    var addedLines: Int? { codeChanges?.addedLines }
    var removedLines: Int? { codeChanges?.removedLines }
    var tokensPerSecond: Double? { outputTokensPerSecond }
    var speedEstimated: Bool { outputSpeedIsEstimated }
}

/// Owned by the VM, so leaving/reopening the strip does not reset a running measurement.
/// Only lifecycle hooks mutate accounting; taking a snapshot never advances a counter.
struct ChatRunStatusMetrics {
    private struct StreamClock {
        let start: Date
        var end: Date?
    }
    private(set) var runID: UUID?
    private(set) var active = false
    /// 快照每秒取一次：只有活跃运行才需要扫全量 blocks，其余情况跳过。
    var isActive: Bool { active }
    private var baselineToolIDs: Set<UUID> = []
    // Unlike a run baseline these survive the next prompt in the same VM.
    private var clearedPreviewIDs = Set<UUID>()
    private var carriedPreviewIDs = Set<UUID>()

    // Reconstructed bubbles may straddle a boundary or get a new UUID.
    // Do not infer membership from toolUseId, tool counts or bubble order.
    private var coveredPreviewRows = Set<String>()
    private var newPreviewIDs = Set<UUID>()

    mutating func resetPreviewWindow() {
        clearedPreviewIDs.removeAll()
        carriedPreviewIDs.removeAll()
        newPreviewIDs.removeAll()
        coveredPreviewRows.removeAll()
    }

    mutating func bindPreviewRows(_ rows: Set<String>, arrived: Set<UUID>) {
        coveredPreviewRows = rows
        newPreviewIDs = arrived
    }

    func showsPreview(_ block: AssistantBlock, inHistory: Bool) -> Bool {
        let id = block.id
        guard !clearedPreviewIDs.contains(id) else { return false }
        if carriedPreviewIDs.contains(id) {
            switch block.toolStatus {
            case .running?, .streaming?: return true
            default: return false
            }
        }
        if let source = block.previewSourceRowID, !coveredPreviewRows.isEmpty {
            return !coveredPreviewRows.contains(source)
        }
        return !inHistory || newPreviewIDs.contains(id)
    }

    mutating func commitPreviewWindow(_ visible: [AssistantBlock], coveredRows: Set<String>,
                                      launchIDs: Set<UUID>) -> [AssistantBlock] {
        // Replaced from DB during the await? Trust the actual source row.
        // A new live tool remains visible even if appended to the same bubble.
        let preview = visible.filter { block in
            if let row = block.previewSourceRowID { return coveredRows.contains(row) }
            return launchIDs.contains(block.id)
        }
        let retired = Set(preview.map(\.id))
        let arrived = Set(visible.map(\.id)).subtracting(retired)
        bindPreviewRows(coveredRows, arrived: arrived)
        commitSeamlessToolCutoff(preview, allowedIDs: launchIDs.union(retired))
        return preview
    }

    /// Snapshot membership is fixed at launch; evaluate completion at commit.
    /// Keep pending tools and tools started after that snapshot live.
    mutating func commitSeamlessToolCutoff(_ preview: [AssistantBlock], allowedIDs: Set<UUID>? = nil) {
        var candidates = knownTools
        for block in preview { candidates[block.id] = block }
        for (id, block) in candidates {
            if let allowedIDs, !allowedIDs.contains(id) { continue }
            switch block.toolStatus {
            case .success?, .failed?, .cancelled?:
                clearedPreviewIDs.insert(id)
                carriedPreviewIDs.remove(id)
                baselineToolIDs.insert(id)
                knownTools.removeValue(forKey: id)
            case .running?, .streaming?:
                carriedPreviewIDs.insert(id)
                if active && !baselineToolIDs.contains(id) { knownTools[id] = block }
            case nil: break
            }
        }
        // A run may have finished while its summary was still in flight.
        // No new blocks enter a finished run; the retained ones stay live.
        frozenToolCounts = nil
    }
    mutating func retireCompletedPreview(_ visible: [AssistantBlock]) {
        for block in visible {
            switch block.toolStatus {
            case .success?, .failed?, .cancelled?:
                clearedPreviewIDs.insert(block.id)
                carriedPreviewIDs.remove(block.id)
            case .running?, .streaming?: carriedPreviewIDs.insert(block.id)
            case nil: break
            }
        }
    }
    // Hold actual blocks across context compaction, without manufacturing terminal states.
    mutating func forgetDiscardedTools(_ discarded: [UUID]) {
        for id in discarded {
            knownTools.removeValue(forKey: id)
            carriedPreviewIDs.remove(id)
        }
    }

    private var knownTools: [UUID: AssistantBlock] = [:]
    private var clocks: [UUID: StreamClock] = [:]
    private var tokens: Int?
    private var estimated = true
    private var frozenToolCounts: (completed: Int, total: Int)?
    private var codeChangeByTool: [String: FileToolIO.LineChanges] = [:]
    private var unknownCodeChangeTools: Set<String> = []
    private var frozenCodeChanges: ChatRunStatusSnapshot.CodeChanges?

    mutating func recordCodeChange(run: UUID, tool: String, change: FileToolIO.LineChanges?, succeeded: Bool) {
        guard active, runID == run, codeChangeByTool[tool] == nil else { return }
        guard succeeded, let change else {
            unknownCodeChangeTools.insert(tool)
            return
        }
        codeChangeByTool[tool] = change
        unknownCodeChangeTools.remove(tool)
    }

    func codeChanges(for tools: [AssistantBlock]) -> ChatRunStatusSnapshot.CodeChanges? {
        guard runID != nil else { return nil }
        if !active { return frozenCodeChanges }
        guard unknownCodeChangeTools.isEmpty else { return nil }
        for tool in tools {
            switch tool.kind {
            case .fileWriteTool, .fileEditTool:
                guard let id = tool.toolUseId, codeChangeByTool[id] != nil else { return nil }
            // These can alter files, but provide no complete before/after evidence.
            case .shellTool, .delegateTool, .memoryTool: return nil
            default: break
            }
        }
        return ChatRunStatusSnapshot.CodeChanges(
            addedLines: codeChangeByTool.values.reduce(0) { $0 + $1.addedLines },
            removedLines: codeChangeByTool.values.reduce(0) { $0 + $1.removedLines })
    }

    @MainActor static func snapshot(vm: AIChatViewModel,
                                    connection: SessionConnectionHealth.State? = nil,
                                    now: Date = Date()) -> ChatRunStatusSnapshot {
        vm.chatRunStatusSnapshot(now: now, connection: connection)
    }

    mutating func begin(run: UUID, existingTools: [AssistantBlock]) {
        runID = run
        active = true
        baselineToolIDs = Set(existingTools.map(\.id))
        knownTools.removeAll()
        frozenToolCounts = nil
        codeChangeByTool.removeAll()
        unknownCodeChangeTools.removeAll()
        frozenCodeChanges = nil
        clocks.removeAll()
        tokens = nil
        estimated = true
    }

    mutating func startStream(run: UUID, stream: UUID, at date: Date) {
        guard active, runID == run, clocks[stream] == nil else { return }
        clocks[stream] = StreamClock(start: date, end: nil)
    }

    mutating func endStream(run: UUID, stream: UUID, at date: Date) {
        guard active, runID == run, let clock = clocks[stream], clock.end == nil else { return }
        clocks[stream]?.end = max(clock.start, date)
    }

    /// Seconds since the earliest stream of this run started. nil when the run has
    /// no clock (loaded history), so the strip shows nothing rather than 0.
    func runElapsed(now: Date) -> TimeInterval? {
        guard runID != nil else { return nil }
        guard let first = clocks.values.map(\.start).min() else { return nil }
        return max(0, now.timeIntervalSince(first))
    }

    mutating func record(run: UUID, tokens: Int, estimated: Bool) {
        guard active, runID == run else { return }
        self.tokens = tokens > 0 ? tokens : nil
        self.estimated = estimated
    }

    mutating func observeTools(_ blocks: [AssistantBlock]) {
        guard active else { return }
        for block in blocks where !baselineToolIDs.contains(block.id) {
            knownTools[block.id] = block
        }
    }

    mutating func finish(at date: Date, tools: [AssistantBlock]) {
        guard active else { return }
        observeTools(tools)
        for id in Array(clocks.keys) {
            guard let clock = clocks[id], clock.end == nil else { continue }
            clocks[id]?.end = max(clock.start, date)
        }
        let blocks = Array(knownTools.values)
        // Retained tools can finish just after cancellation closes the run.
        let pending = blocks.contains { block in
            guard carriedPreviewIDs.contains(block.id) else { return false }
            switch block.toolStatus {
            case .running?, .streaming?: return true
            default: return false
            }
        }
        frozenToolCounts = pending ? nil : (Self.completedCount(blocks), blocks.count)
        frozenCodeChanges = codeChanges(for: blocks)
        active = false
    }

    func toolCounts(visible: [AssistantBlock], all: [AssistantBlock]) -> (completed: Int, total: Int) {
        if let frozenToolCounts { return frozenToolCounts }
        return toolCounts(for: tools(visible: visible, all: all))
    }

    func toolCounts(for blocks: [AssistantBlock]) -> (completed: Int, total: Int) {
        if let frozenToolCounts { return frozenToolCounts }
        return (Self.completedCount(blocks), blocks.count)
    }

    func tools(visible: [AssistantBlock], all: [AssistantBlock]) -> [AssistantBlock] {
        guard runID != nil else { return visible }
        var result = knownTools
        // `all` also retains this run's real blocks moved into compacted history.
        // Never add late blocks to a finished run.
        if active {
            for block in all where !baselineToolIDs.contains(block.id) {
                result[block.id] = block
            }
        }
        return Array(result.values)
    }

    func output(now: Date) -> (tokens: Int?, speed: Double?, estimated: Bool) {
        guard let tokens, tokens > 0 else { return (nil, nil, estimated) }
        let duration = clocks.values.reduce(0.0) { total, clock in
            total + max(0, (clock.end ?? now).timeIntervalSince(clock.start))
        }
        guard duration.isFinite, duration > 0 else { return (tokens, nil, estimated) }
        let speed = Double(tokens) / duration
        return (tokens, speed.isFinite ? speed : nil, estimated)
    }

    /// [T-compact-seamless-clear-tools] 压缩成功后清空状态条的工具计数。
    /// `baseline` 是压缩完成后仍留在消息里的 block：它们属于摘要前的内容，
    /// 不能算进"本轮工具"，之后新增的 block 才计入。
    mutating func resetToolCounts(baseline: Set<UUID>) {
        knownTools.removeAll()
        baselineToolIDs = baseline
    }

    static func completedCount(_ blocks: [AssistantBlock]) -> Int {
        blocks.reduce(0) { count, block in
            switch block.toolStatus {
            case .success?, .failed?, .cancelled?: return count + 1
            case .streaming?, .running?, nil: return count
            }
        }
    }

    static func fraction(used: Int, total: Int) -> Double? {
        guard used >= 0, total > 0 else { return nil }
        return min(1, max(0, Double(used) / Double(total)))
    }
}

@MainActor extension AIChatViewModel {
    /// The parent may not consume a report until the current turn finishes.
    /// Only live progress from that specific child counts toward the badge.
    private func pendingStripPromptCount(sessionID: String?) -> Int {
        var count = 0
        for prompt in promptQueue {
            if let report = prompt.subagentReport {
                guard report.kind == .progress, let sessionID,
                      let job = AgentJobRegistry.shared.job(id: report.jobID),
                      job.target.parentSessionId == sessionID,
                      job.state == .running || job.state == .pending else { continue }
            }
            count += 1
        }
        return count
    }

    /// Poll from a modest TimelineView (e.g. 1Hz) while visible, or observe the
    /// VM, nested blocks, UserAskCenter and SessionConnectionHealth. VM alone
    /// does not forward all nested @Published changes. No click action is installed.
    func chatRunStatusSnapshot(now: Date = Date(), connection: SessionConnectionHealth.State? = nil) -> ChatRunStatusSnapshot {
        // [T-strip-idle-scan] 这个函数每秒被 TimelineView 调一次。空闲/历史会话
        // 没有活跃运行，`tools(visible:all:)` 根本不会读 all，全量扫一遍所有消息的
        // 每个 block 是纯浪费 —— 长会话下每秒几万次遍历。
        let allTools: [AssistantBlock] = (chatRunMetrics.runID != nil && chatRunMetrics.isActive)
            ? messages.filter { $0.role == .assistant }
                .flatMap { $0.blocks.filter { $0.toolStatus != nil } }
            : []
        let visible: [AssistantBlock]
        if chatRunMetrics.runID == nil {
            // Loaded history has no trustworthy live clock. Scope tools to the
            // latest committed user prompt; queued prompts are future input.
            let start = messages.lastIndex { $0.role == .user && !$0.isQueued && !$0.isInternalBridge }
            let ids = Set(messages.dropFirst(start.map { $0 + 1 } ?? messages.count)
                .filter { $0.role == .assistant }.flatMap { $0.blocks }.map(\.id))
            visible = toolPreviewBlocks.filter { ids.contains($0.id) }
        } else {
            // With a run ID the ledger uses knownTools plus `all`, never
            // the preview list. Avoid a second walk of the transcript.
            visible = []
        }
        let countedTools = chatRunMetrics.tools(visible: visible, all: allTools)
        let counts = chatRunMetrics.toolCounts(for: countedTools)
        let completed = counts.completed
        let output = chatRunMetrics.output(now: now)
        let sid = sessionId
        // 只取一次 `.events`：它是 @Published 数组，重复访问等于重复拷贝。
        let allEvents = SessionAttentionCenter.shared.events
        let events = sid.map { id in allEvents.filter { $0.sessionID == id } } ?? []
        let awaiting = events.contains { ["approval", "permission", "question"].contains($0.kind) }
            || UserAskCenter.shared.hasPendingAsk(inSession: sid)
            || !ChatExecutionControl.shared.pending(for: executionControlSessionID).isEmpty
            || showCompactBeforeSendPrompt || showContextExhaustedPrompt
        let recovering = connection?.recovery ?? (sid.map { SessionConnectionHealth.shared.status($0).recovery } ?? false)
        let tail = messages.last { !$0.isQueued && !$0.isInternalBridge && ($0.role == .assistant || $0.role == .user) }
        let failed = (tail?.role == .assistant && tail?.error != nil) || errorMessage != nil
        // A quiet transcript is not the same as idle: child agents can still run.
        let hasLiveChildren = sid.map { id in
            AgentJobRegistry.shared.list().contains {
                $0.target.parentSessionId == id && ($0.state == .running || $0.state == .pending)
            }
        } ?? false
        let state: ChatRunStatusSnapshot.State
        // Native work and compaction are real, observable states of their own;
        // they are not "working" (no model turn is running) and not "idle".
        let sessionKinds = Set(events.map(\.kind))
        // 全局只需要判断有没有 respringPrepared，不必建整张 kind 集合。
        let respringPrepared = allEvents.contains { $0.kind == "respringPrepared" }
        if isCompacting { state = .compacting }
        else if respringPrepared { state = .respringing }
        else if sessionKinds.contains("install") { state = .installing }
        else if sessionKinds.contains("build") { state = .building }
        else if sessionKinds.contains("environment") { state = .preparing }
        else if sessionKinds.contains("nativeRun") { state = .nativeRunning }
        // A finished task keeps its result on the strip until the next one
        // starts in the same session.
        else if let done = SessionAttentionCenter.shared.lastCompletedTask,
                done.sessionID == sid, done.succeeded {
            state = done.kind == "install" ? .installed : .built
        }
        else if awaiting { state = .waitingForConfirmation }
        else if isProcessing && recovering { state = .reconnecting }
        else if isProcessing { state = .working }
        else if hasLiveChildren { state = .childrenRunning }
        else if failed && !userDidCancel { state = .failed }
        else { state = .idle }
        let context = contextUsage.flatMap {
            ChatRunStatusMetrics.fraction(used: $0.usedTokens, total: $0.windowTokens)
        }
        return ChatRunStatusSnapshot(
            state: state, completedTools: completed, totalTools: counts.total,
            contextFraction: context,
            toolCompletionFraction: ChatRunStatusMetrics.fraction(used: completed, total: counts.total),
            codeChanges: chatRunMetrics.codeChanges(for: countedTools),
            outputTokensPerSecond: output.speed, outputSpeedIsEstimated: output.estimated,
            outputTokens: output.tokens,
            elapsed: chatRunMetrics.runElapsed(now: now),
            queuedPrompts: pendingStripPromptCount(sessionID: sid),
            awaitingDeadline: UserAskCenter.shared.pendingAsks(inSession: sid ?? "").first?.expiresAt)
    }
}
