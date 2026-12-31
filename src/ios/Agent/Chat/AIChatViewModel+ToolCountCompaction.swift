import Foundation
import SwiftUI
import UIKit

/// A merged ChatMessage may represent hundreds of requests. Both trigger and
/// summary must use the same raw history boundary, including after reload/undo.
enum CompactTurnWindow {
    /// nil means an orphaned marker, not permission to summarize everything again.
    static func start(in history: [AgentMessage], after marker: CompactMarker?) -> Int? {
        guard let marker else { return 0 }
        if marker.version < 2, let kept = marker.firstKeptMessageId ?? marker.boundaryMessageId {
            return history.lastIndex { $0.dbMessageId == kept }
        }
        guard let anchor = marker.lastCompactedMessageId,
              let idx = history.lastIndex(where: { $0.dbMessageId == anchor }) else { return nil }
        return idx + 1
    }

    /// 一条 assistant 记录是否算一轮：桥接提示、空占位和中断回复都不算。
    static func counts(_ entry: AgentMessage) -> Bool {
        entry.role == .assistant && !entry.isInterrupted && !entry.parts.isEmpty
            && !RawMessage.isLegacyBridgeRow(entry)
    }

    static func count(in history: [AgentMessage], after marker: CompactMarker?) -> Int? {
        guard let start = start(in: history, after: marker) else { return nil }
        return history[start...].filter(counts).count
    }

    /// [T-compact-turn-diagnostic] 被排除的 assistant 条数（空回复 / 中断 /
    /// 桥接提示）。服务端按请求次数计轮，这些请求也占配额，所以设置页要把
    /// 「会话累计」与「未计入」分开显示，否则用户看到的数会比服务端少一截。
    static func skipped(in history: [AgentMessage], after marker: CompactMarker?) -> Int {
        guard let start = start(in: history, after: marker) else { return 0 }
        return history[start...].filter { $0.role == .assistant && !counts($0) }.count
    }
}

/// Captured synchronously at the completed batch, before yielding to another
/// request or waiting for a different session's summary. Never use the later tail.
struct CompactBatchBoundary {
    let sessionID: String
    let previousMarkerID: String?
    let endID: String
}

/// No timer or nested network retry. A new, completed boundary can probe
/// once per run after cooldown. Another failure waits for the next run.
struct SeamlessRecovery {
    private var failure: CompactBatchBoundary?
    private var failedRun: UUID?
    private var blockedRun: UUID?
    private var notBefore: TimeInterval = 0

    mutating func record(_ batch: CompactBatchBoundary, run: UUID, now: TimeInterval) {
        blockedRun = failedRun == run ? run : nil
        failedRun = run
        failure = batch
        notBefore = now + (blockedRun == nil ? 15 : 60)
    }

    func allows(_ batch: CompactBatchBoundary, run: UUID, now: TimeInterval) -> Bool {
        guard let failure, failure.sessionID == batch.sessionID,
              failure.previousMarkerID == batch.previousMarkerID else { return true }
        return now >= notBefore && batch.endID != failure.endID && run != blockedRun
    }
}

extension AIChatViewModel {
    // Tool preview counts tools; it is deliberately independent of reply turns.
    var toolPreviewBlocks: [AssistantBlock] {
        var preview: [AssistantBlock] = []
        for message in messages where message.role == .assistant {
            for block in message.blocks where block.toolStatus != nil {
                if chatRunMetrics.showsPreview(block, inHistory: message.isCompactedHistory) {
                    preview.append(block)
                }
            }
        }
        return preview
    }
    var activeToolPreviewCount: Int { toolPreviewBlocks.count }
    var totalToolCount: Int {
        messages.filter { $0.role == .assistant }.reduce(0) { $0 + $1.blocks.filter { $0.toolStatus != nil }.count }
    }
    var modelReplyTurnCount: Int? {
        CompactTurnWindow.count(in: agentHistory, after: cachedLatestMarker)
    }

    /// [T-compact-turn-diagnostic] 整个会话累计的模型回复轮次（不按摘要边界
    /// 切分）。Codex / ChatGPT 服务端按会话累计计轮，压缩不会清零它，所以
    /// 设置页需要同时给出这个数，才能解释「本段 87 轮、服务端已到 100」。
    var cumulativeReplyTurnCount: Int? {
        CompactTurnWindow.count(in: agentHistory, after: nil)
    }

    /// 本段里被排除的 assistant 条数（空回复、中断回复、桥接提示）。
    var skippedModelReplyTurns: Int {
        CompactTurnWindow.skipped(in: agentHistory, after: cachedLatestMarker)
    }

    /// Unlike a dismissible banner the settings page must still explain a paused mode.
    var compactionSettingsDiagnostic: String? {
        if let diagnostic = rawToolCountCompactionStatusNotice { return diagnostic }
        guard !isCompacting, !seamlessCompactionScheduled, !compactEntryLocked,
              !lastCompactAttemptWasCancelled, !lastCompactAttemptWasNoOp else { return nil }
        return lastCompactAttemptDiagnostic
    }

    /// [T-compact-turn-limit] 当前模型是否受 Codex / ChatGPT 后端 100 轮限制。
    ///
    /// 判定口径与 OpenAIProvider 选择 Codex 端点时一致：OpenAI 家族的 OAuth
    /// 凭证、没有自定义 base —— 那正是 `chatgpt.com/backend-api/codex/responses`
    /// 这条路径。第三方 Responses 兼容端点没有这个上限，不能被误钳。
    static func isCodexLimitedModel(_ entry: ModelEntry) -> Bool {
        let store = ProviderConfigStore.shared
        guard let instance = store.instance(for: entry.providerInstanceId) else { return false }
        guard instance.credentialType == .oauth, instance.customBaseURL == nil else { return false }
        switch instance.providerType {
        case .openAI, .openAIResponses: return true
        default: return false
        }
    }
    /// Persist per-session so reopening a failed conversation cannot re-arm a tight loop.
    var toolCountAutomaticCompactionSuppressed: Bool {
        get {
            if let sessionId {
                return UserDefaults.standard.bool(forKey: "toolAutomation.skippedAfterFailure.\(sessionId)")
            }
            return toolCountCompactionSkipNotice != nil
        }
        set {
            if let sessionId {
                UserDefaults.standard.set(newValue, forKey: "toolAutomation.skippedAfterFailure.\(sessionId)")
            }
            if !newValue {
                toolCountCompactionSkipNotice = nil
                if let sessionId {
                    UserDefaults.standard.removeObject(forKey: "toolAutomation.skipDiagnostic.\(sessionId)")
                }
            }
        }
    }
    var toolCountCompactionStatusNotice: String? {
        guard let diagnostic = rawToolCountCompactionStatusNotice else { return nil }
        let dismissed = sessionId.flatMap { UserDefaults.standard.string(forKey: "toolAutomation.dismissedDiagnostic.\($0)") }
            ?? dismissedToolCountDiagnostic
        return diagnostic == dismissed ? nil : diagnostic
    }
    func dismissToolCountCompactionNotice() {
        guard let diagnostic = rawToolCountCompactionStatusNotice else { return }
        dismissedToolCountDiagnostic = diagnostic
        if let sessionId {
            UserDefaults.standard.set(diagnostic, forKey: "toolAutomation.dismissedDiagnostic.\(sessionId)")
        }
        // Acknowledging the notice must NOT re-arm failed automatic compaction.
    }
    private var rawToolCountCompactionStatusNotice: String? {
        if let toolCountCompactionSkipNotice { return toolCountCompactionSkipNotice }
        guard toolCountAutomaticCompactionSuppressed else { return nil }
        if let sessionId,
           let diagnostic = UserDefaults.standard.string(forKey: "toolAutomation.skipDiagnostic.\(sessionId)") {
            // Legacy notices may embed a provider body, reflection and userInfo.
            if diagnostic.contains("UserInfo:") || diagnostic.contains("LLMError.") || diagnostic.localizedCaseInsensitiveContains("<html") {
                let status = diagnostic.range(of: #"HTTP [1-5][0-9]{2}\b"#, options: .regularExpression)
                    .map { String(diagnostic[$0]) } ?? ""
                return "此前自动压缩未完成。\(status) 已隐藏旧版响应详情，可手动压缩或重新选择模式。"
            }
            return diagnostic
        }
        return "此前工具次数压缩未完成，本会话已跳过后续自动压缩；可继续任务，或手动压缩、重新选择自动模式后重试。"
    }
    func preserveToolCountCompactionDiagnostic() {
        guard let sessionId, let toolCountCompactionSkipNotice else { return }
        UserDefaults.standard.set(toolCountCompactionSkipNotice, forKey: "toolAutomation.skipDiagnostic.\(sessionId)")
    }
    func recoverLegacySeamlessFallback() {
        guard let sessionId, ToolCountAutomationMode.takeLegacyFallback(
            scope: sessionId, enabled: ToolCountAutomationMode.seamless(scope: projectSettingsScope)
        ) else { return }
        let prior = UserDefaults.standard.string(forKey: "toolAutomation.skipDiagnostic.\(sessionId)") ?? ""
        let retryable = prior.range(of: #"(?m)^(?:[A-Za-z_][A-Za-z0-9_]*\.)?LLMError\.(transientError|networkError)\("#, options: .regularExpression) != nil
        if !toolCountAutomaticCompactionSuppressed || retryable {
            resetToolCountCompactionSuppression()
        }
    }

    func resetToolCountCompactionSuppression() {
        dismissedToolCountDiagnostic = nil
        if let sessionId { UserDefaults.standard.removeObject(forKey: "toolAutomation.dismissedDiagnostic.\(sessionId)") }
        toolCountAutomaticCompactionSuppressed = false
    }
    nonisolated static func isLegacyToolCountCompactionError(_ text: String) -> Bool {
        text.contains("Minis.ToolCountCompaction") &&
            (text.range(of: #"Code\s*=?\s*1(?!\d)"#, options: .regularExpression) != nil || text.contains("压缩未完成"))
    }
    /// Old Code=1 errors happened AFTER a completed batch. Resume without dropping
    /// an assistant history entry (normal retry may do that) or replaying its tools.
    func recoverLegacyToolCountCompactionFailure() {
        settlePendingStop(before: "toolCountCompactionRecovery")
        guard !isProcessing, !isCompacting,
              let tail = messages.last(where: { $0.role == .assistant }),
              let error = tail.error, Self.isLegacyToolCountCompactionError(error) else { return }
        toolCountAutomaticCompactionSuppressed = true
        toolCountCompactionSkipNotice = "已跳过工具次数自动压缩，继续当前会话。\n\n历史错误诊断：\n" + error
        preserveToolCountCompactionDiagnostic()
        clearCompactStatusRows()
        // The interrupted turn must be the tail; never truncate a later prompt.
        guard messages.last?.id == tail.id else { return }
        canResume = true
        resume()
    }
    /// 运行状态、失败降级与客户端标识仍按会话隔离，不能用项目偏好键。
    var automationScope: String { sessionId ?? draftId ?? "unsaved" }

    /// [T-compact-context-trigger] 上下文是否已达到该模型的压缩阈值。
    /// 独立于轮次设置：模型窗口是硬限制，用户把轮次设得很高也必须在这里压。
    func contextNearCompactionThreshold() -> Bool {
        guard let entry = resolveCurrentEntry() else { return false }
        let resolved = resolvedContextWindow(for: entry.model)
        guard resolved.window > 0 else { return false }
        let policy = ContextPolicy(contextWindow: resolved.window, isUserCap: resolved.isUserCap)
        guard policy.compactThreshold > 0, !policy.exhaustedOnly else { return false }
        return measureOutboundContextTokens() >= policy.compactThreshold
    }

    /// [T-compact-seamless] 无感压缩：后台生成摘要，会话照常进行。
    ///
    /// 刻意不等它：摘要落库后 `cachedLatestMarker` 更新，下一轮请求自然改用
    /// 摘要；这期间循环继续，横幅照常显示本次压缩的用时与预计剩余时间。
    func startSeamlessCompaction(anchor: UUID, batch: CompactBatchBoundary) {
        guard !isCompacting, !seamlessCompactionScheduled, !compactEntryLocked else { return }
        // Capture the tool ledger at the same boundary as the history batch.
        // A main-turn tool created while the summary is in flight must not be
        // cleared when the older marker commits.
        let seamlessToolPreviewIDs = Set(toolPreviewBlocks.map { $0.id })
        let launchRun = receivedOutputRunID
        seamlessCompactionScheduled = true
        // [T-compact-seamless] 挂到 compactTask，Stop/切会话的取消逻辑才找得到它；
        // 否则用户按停止后后台摘要仍会继续调用模型。
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.seamlessCompactionScheduled = false
                self.compactTask = nil
                if self.drainAfterSeamless {
                    self.drainAfterSeamless = false
                    if !Task.isCancelled, !self.userDidCancel, self.sessionId == batch.sessionID {
                        self.startDrainIfIdle(reason: "after-seamless")
                    }
                }
            }
            guard !Task.isCancelled, !self.compactEntryLocked, !self.isCompacting,
                  self.sessionId == batch.sessionID, self.cachedLatestMarker?.id == batch.previousMarkerID else { return }
            await self.compactBefore(anchor, allowDuringProcessing: true, seamless: true,
                                      batch: batch, seamlessToolPreviewIDs: seamlessToolPreviewIDs)
            guard !Task.isCancelled, self.sessionId == batch.sessionID else { return }
            // No-op, cancellation and contention never consume new replies. Only
            // the verified marker written in compactBefore advances the window.
            if self.lastCompactAttemptWasNoOp { return }
            if self.compactProgressCommitted {
                self.resetToolCountCompactionSuppression()
                ToolCountAutomationMode.setSeamlessFallback(false, scope: self.automationScope)
            } else if self.lastCompactAttemptWasCancelled || self.cachedLatestMarker?.id != batch.previousMarkerID {
                return
            } else if self.lastCompactAttemptWasTransient {
                self.seamlessRecovery.record(batch, run: launchRun, now: ProcessInfo.processInfo.systemUptime)
                self.toolCountAutomaticCompactionSuppressed = false
                self.toolCountCompactionSkipNotice = "无感摘要暂时不可用，已保留上下文。冷却后在新的批次边界再试，也可手动压缩。\n"
                    + (self.lastCompactAttemptDiagnostic ?? "")
            } else {
                // [T-compact-seamless-fallback] 无感失败不再暂停自动压缩：
                // 只把本会话切到默认（阻塞）压缩，下一个轮次边界同步执行。
                ToolCountAutomationMode.setSeamlessFallback(true, scope: self.automationScope)
                self.toolCountAutomaticCompactionSuppressed = false
                self.toolCountCompactionSkipNotice =
                    "无感压缩未完成，本会话已切换为默认压缩方式（到阈值时同步压缩）。\n\n诊断详情：\n"
                    + (self.lastCompactAttemptDiagnostic ?? "摘要标记未更新。")
                self.preserveToolCountCompactionDiagnostic()
                self.transientNotice = "无感压缩未完成，已切换为默认压缩方式。"
            }
        }
        compactTask = task
    }

    /// [T-compact-seamless-clear-tools] 压缩成功后把状态条的工具计数清零：
    /// 已完成工具都已进摘要，再计入「本轮工具」没有意义。
    func clearRunToolCounts() {
        let ids = Set(messages.filter { $0.role == .assistant }.flatMap { $0.blocks }.map(\.id))
        chatRunMetrics.resetToolCounts(baseline: ids)
    }

    func setToolAutomationMode(_ mode: ToolCountAutomationMode) {
        resetToolCountCompactionSuppression()
        ToolCountAutomationMode.setSeamlessFallback(false, scope: automationScope)
        seamlessRecovery = SeamlessRecovery()
        toolAutomationMode = mode
        if mode == .off { toolContinuationPending = false }
    }
    // 手动压缩和新会话续接共用一个批次边界，先排队的请求优先。
    var toolBoundaryRequestPending: Bool {
        toolCountManualCompactPending || toolContinuationPending
    }

    func clearQueuedToolCompactionRequests() {
        if toolCountManualCompactPending { toolCountManualCompactPending = false }
        if toolContinuationPending { toolContinuationPending = false }
    }

    func requestToolContinuation() {
        guard !isCompacting, !seamlessCompactionScheduled, !compactEntryLocked,
              !toolContinuationBusy, !toolBoundaryRequestPending else { return }
        resetToolCountCompactionSuppression()
        if isProcessing {
            toolContinuationPending = true
            transientNotice = "已安排新会话续接，当前处理完成后执行。"
        } else {
            guard compactTask == nil, let sid = sessionId else { return }
            toolContinuationPending = true
            startCompactTask(origin: .slashCommand) { [self] in
                // An invalid boundary must not leave both buttons disabled.
                let owner = compactTask
                defer {
                    if let owner, compactTask == owner {
                        if sessionId == sid { toolContinuationPending = false }
                        compactTask = nil
                    }
                }
                guard !Task.isCancelled, sessionId == sid, toolContinuationPending else { return }
                do { _ = try await compactToolCountBoundaryIfNeeded() }
                catch { appendSystemInfo(error.localizedDescription, icon: "exclamationmark.triangle") }
            }
        }
    }
    func requestToolbarCompaction() {
        guard !isCompacting, !seamlessCompactionScheduled, !compactEntryLocked,
              !toolContinuationBusy, !toolBoundaryRequestPending else { return }
        resetToolCountCompactionSuppression()
        if isProcessing {
            toolCountManualCompactPending = true
            transientNotice = "已安排手动压缩，当前处理完成后执行。"
        } else { compactAll() }
    }
    /// Called only at completed request/tool-batch boundaries, never during tool execution.
    /// Reply count is a convenience threshold, not a context-capacity limit. A failed
    /// optional summary keeps this loop/history intact; the normal context guard still applies.
    func compactToolCountBoundaryIfNeeded() async throws -> Bool {
        try await compactToolCountBoundaryIfNeeded(streamingRow: nil)
    }

    func compactToolCountBoundaryIfNeeded(streamingRow: UUID?) async throws -> Bool {
        guard !isCompacting, !compactEntryLocked, !seamlessCompactionScheduled,
              !toolContinuationBusy, !isHelper, let sid = sessionId else { return false }
        recoverLegacySeamlessFallback()
        let requested = toolBoundaryRequestPending
        if !requested {
            guard !toolCountAutomaticCompactionSuppressed else { return false }
            let threshold = toolAutomationMode.threshold(scope: projectSettingsScope)
            let turns = modelReplyTurnCount
            let turnThresholdHit = threshold.map { (turns ?? 0) >= $0 } ?? false
            // No new completed replies after the marker: do not re-summarize it
            // on every iteration. The hard context guard still runs in the loop.
            guard turnThresholdHit || ((turns ?? 0) > 0 && contextNearCompactionThreshold()) else { return false }
        }
        try Task.checkCancellation()
        if userDidCancel { throw CancellationError() }
        // Never infer the raw cutoff from the first sort order of a merged
        // bubble. Queued prompts do not belong to the completed batch either.
        guard let tail = agentHistory.last, let endID = tail.dbMessageId,
              requested || !Self.isRealUserText(tail),
              let anchor = messages.last(where: {
                  ($0.role == .assistant || $0.role == .user) && !$0.isQueued && !$0.isInternalBridge
              })?.id else { return false }
        let batch = CompactBatchBoundary(sessionID: sid, previousMarkerID: cachedLatestMarker?.id, endID: endID)
        let continueAfter = !toolCountManualCompactPending && (toolContinuationPending || toolAutomationMode.continuesInNewSession)
        let mode = toolAutomationMode
        clearQueuedToolCompactionRequests()
        toolContinuationBusy = continueAfter
        defer { toolContinuationBusy = false }

        // [T-compact-seamless-manual] 无感开启且不续接时，自动压缩和运行中
        // 手动压缩都放到后台跑，循环立刻继续。只有需要新会话续接时才等默认
        // 压缩完成。手动请求不能因为排队到轮次边界就被误判为非无感。
        // [T-compact-seamless-fallback] 前台/后台都走无感，不再因为切到后台
        // 强制改回默认（阻塞）压缩；只有无感压缩真正失败后才切默认方式。
        if !continueAfter,
           ToolCountAutomationMode.seamless(scope: projectSettingsScope),
           !ToolCountAutomationMode.seamlessFallback(scope: automationScope) {
            if !requested && !seamlessRecovery.allows(batch, run: receivedOutputRunID,
                                                       now: ProcessInfo.processInfo.systemUptime) {
                return false // optional only; the loop still enforces capacity
            }
            // Freeze the completed bubble before the next SSE request can
            // append to it. True asks the existing loop to start a fresh row;
            // it is NOT permission to gray history or advance the marker.
            let split = streamingRow == anchor && messages.contains { row in
                row.id == anchor && row.role == .assistant && (!row.blocks.isEmpty || !row.content.isEmpty)
            }
            startSeamlessCompaction(anchor: anchor, batch: batch)
            return split && seamlessCompactionScheduled
        }

        let before = cachedLatestMarker?.id
        await compactBefore(anchor, allowDuringProcessing: true, batch: batch)
        try Task.checkCancellation()
        guard sessionId == sid else { throw CancellationError() }
        if userDidCancel || lastCompactAttemptWasCancelled { throw CancellationError() }
        // No-op must not advance the saved marker or erase a pending tail.
        if lastCompactAttemptWasNoOp, cachedLatestMarker?.id == before {
            resetToolCountCompactionSuppression()
            clearCompactStatusRows()
            lastCompactAttemptDiagnostic = nil
            return false
        }
        guard cachedLatestMarker?.id != before else {
            toolCountAutomaticCompactionSuppressed = true
            toolCountCompactionSkipNotice = "按轮次压缩未完成，已跳过本会话的后续自动压缩，自动继续当前任务。自动模式保持为「\(mode.title(scope: projectSettingsScope))」。可手动压缩或重新选择自动模式后重试。\n\n诊断详情：\n" +
                (lastCompactAttemptDiagnostic ?? "摘要标记未更新；原有会话历史和已执行工具保持不变。")
            preserveToolCountCompactionDiagnostic()
            // The failed loading/status row belongs to this optional attempt, not
            // a turn failure. Its full diagnostic is retained by the notice above.
            clearCompactStatusRows()
            transientNotice = "已跳过本次自动压缩，继续当前会话。"
            return false
        }
        resetToolCountCompactionSuppression()
        if continueAfter { try await continueToolTaskInNewSession(mode: mode) }
        return true
    }
}

@MainActor struct ToolCountCompactionControls: View {
    @ObservedObject var vm: AIChatViewModel
    @State private var showModes = false
    var body: some View {
        HStack(spacing: 3) {
            Button { showModes = true } label: {
                Text("自动").foregroundStyle(vm.toolAutomationMode != .off ? Color.orange : ChatColors.secondaryText)
            }
            .disabled(vm.isCompacting || vm.toolContinuationBusy)
            .accessibilityLabel("自动处理：" + vm.toolAutomationMode.title(scope: vm.projectSettingsScope))
            .sheet(isPresented: $showModes) {
                MinisNavigationStack { ToolAutomationModeSheet(vm: vm) }
            }
            Text("/").foregroundStyle(ChatColors.secondaryText)
            Button { vm.requestToolbarCompaction() } label: { Text("手动").foregroundStyle(ChatColors.secondaryText) }
                .disabled(vm.isCompacting || vm.toolContinuationBusy || vm.toolBoundaryRequestPending)
                .accessibilityLabel("手动压缩一次")
        }
        .font(.system(size: 10))
        .buttonStyle(.plain)
        .fixedSize()
    }
}

/// System UIMenu subtitles truncate after two lines. A real list makes the
/// entire explanation readable at Dynamic Type sizes on iOS15 and later.
@MainActor struct ToolAutomationModeSheet: View {
    @ObservedObject var vm: AIChatViewModel
    @Environment(\.dismiss) private var dismiss
    // [T-tool-compact-custom] 自定义轮数的输入状态。
    @State private var customText = ""
    @FocusState private var customFocused: Bool
    /// [T-compact-auto-execute] 橙色提示里的「自动执行」确认。
    @State private var confirmingAutoExecute = false
    /// [T-compact-seamless] 无感压缩开关。默认关闭＝现有行为。
    private var seamlessEnabled: Bool { ToolCountAutomationMode.seamless(scope: vm.projectSettingsScope) }
    private var projectCustomThreshold: Int { ToolCountAutomationMode.customThreshold(scope: vm.projectSettingsScope) }
    @State private var editingScope: String?
    @State private var savedCount: Int?
    // [T-client-identity] 客户端标识开关：本会话独立，默认关闭。
    @State private var clientIdentityOn = false
    @State private var clientIdentityChoice: ProviderClientIdentity = .codexCLI
    @State private var clientIdentityResponses = false

    /// 无感开关的说明。长三元直接写在 Text 里会让类型检查超时（1.15.82 构建
    /// 就是死在这一行），提出来单独给类型检查器一个短表达式。
    private var seamlessHint: String {
        if seamlessEnabled && ToolCountAutomationMode.seamlessFallback(scope: vm.automationScope) {
            return "上次无感压缩未完成，本会话暂用默认压缩。关闭再打开此开关可重试无感压缩。"
        }
        if seamlessEnabled {
            return "后台生成摘要，任务照常继续。成功后在本会话显示摘要分隔线，已完成的工具从预览清除，运行中的保留。手动压缩也走无感；失败时自动切换为默认压缩。"
        }
        return "关闭时为现有行为：等压缩完成再继续。"
    }

    private func currentState(turns: Int?, threshold: Int?) -> String {
        if vm.toolContinuationBusy { return "正在续接新会话" }
        if vm.isCompacting {
            return (vm.seamlessCompactionScheduled ? "无感压缩中 · " : "压缩中 · ") + vm.compactProgressPhase
        }
        if vm.seamlessCompactionScheduled || vm.compactEntryLocked { return "已排队，等待压缩" }
        if vm.toolCountManualCompactPending { return "已安排手动压缩" }
        if vm.toolContinuationPending { return "已安排新会话续接" }
        if vm.toolCountAutomaticCompactionSuppressed { return "自动压缩已暂停，重新选择档位可恢复" }
        guard let turns else { return "上次摘要边界已变化，请重新加载会话" }
        guard let threshold else { return "按轮次自动压缩已关闭" }
        if turns >= threshold {
            return vm.isProcessing ? "已达阈值，等待当前批次结束" : "已达阈值，下次运行时检查"
        }
        return vm.isProcessing ? "正在累计模型回复" : "等待下一轮模型回复"
    }

    /// agentHistory is not @Published. Refresh only while the settings view is
    /// on screen; database reads are keyed by session + marker, not the timer.
    private var liveStatus: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let turns = vm.modelReplyTurnCount
            let threshold = vm.toolAutomationMode.threshold(scope: vm.projectSettingsScope)
            VStack(alignment: .leading, spacing: 8) {
                if let turns, let threshold {
                    Text("当前 \(turns)/\(threshold) 轮 · 剩余 \(max(0, threshold - turns)) 轮")
                        .font(.headline).monospacedDigit()
                    ProgressView(value: min(1.0, Double(turns) / Double(threshold)))
                } else if let turns {
                    Text("本段已回复 \(turns) 轮").font(.headline)
                }
                // [T-compact-turn-diagnostic] 服务端按会话累计计轮，压缩不清零；
                // 只显示「本段」会让用户以为服务端也停了同一处。
                if let cumulative = vm.cumulativeReplyTurnCount, let turns {
                    let skipped = vm.skippedModelReplyTurns
                    Text(skipped > 0
                         ? "会话累计 \(cumulative) 轮（本段 \(turns) 轮，另有 \(skipped) 轮未计入：空回复、中断或桥接提示）"
                         : "会话累计 \(cumulative) 轮（服务端按会话累计计，压缩不清零）")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(currentState(turns: turns, threshold: threshold)).font(.subheadline)
                if let count = savedCount {
                    Text("本会话已保存 \(count) 次成功压缩记录").font(.caption).foregroundStyle(.secondary)
                }
                if let marker = vm.cachedLatestMarker {
                    Text("上次成功：\(marker.createdAt.formatted(date: .abbreviated, time: .standard))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let diagnostic = vm.compactionSettingsDiagnostic {
                    Text(diagnostic).font(.footnote).foregroundColor(.orange)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
            .task(id: vm.automationScope + ":" + (vm.cachedLatestMarker?.id ?? "-")) {
                savedCount = nil
                guard let sid = vm.sessionId else { savedCount = 0; return }
                let count = await ChatStore.shared.compactMarkerCount(sessionId: sid)
                guard !Task.isCancelled, vm.sessionId == sid else { return }
                savedCount = count
            }
        }
    }

    var body: some View {
        List {
            Section("当前会话进度") {
                liveStatus
                Text("每次模型回复算一轮，一轮可调用多个工具。状态条显示本次任务的工具总数，压缩后不清零。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                row(.off)
            }
            Section("项目自动压缩") {
                Text(vm.projectSettingsScope == "unassigned"
                     ? "未归属项目的会话共享这些设置，轮数各自累计。"
                     : "同一项目共享自动模式、轮数和无感开关。每个会话单独计数。")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle(isOn: Binding(get: { seamlessEnabled }, set: { value in
                    ToolCountAutomationMode.setSeamless(value, scope: vm.projectSettingsScope, sessionScope: vm.automationScope)
                })) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("无感压缩")
                        Text(seamlessHint)
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                customRow
                ForEach(ToolCountAutomationMode.allCases.filter {
                    !$0.continuesInNewSession && $0 != .off && $0 != .custom
                }, id: \.rawValue) { row($0) }
            }
            Section {
                Toggle(isOn: $clientIdentityOn) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("伪装为官方客户端")
                        Text("开启后本会话的请求会带上官方客户端的标识头（User-Agent、originator 等），让服务端按官方客户端处理；只改标识头，不改地址、鉴权与请求体。")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .onChange(of: clientIdentityOn) { value in
                    ProviderClientIdentity.set(value ? clientIdentityChoice : nil, scope: vm.automationScope)
                }
                if clientIdentityOn {
                    Picker("客户端", selection: $clientIdentityChoice) {
                        ForEach(ProviderClientIdentity.allCases) { identity in
                            Text(identity.title).tag(identity)
                        }
                    }
                    .onChange(of: clientIdentityChoice) { value in
                        guard clientIdentityOn else { return }
                        ProviderClientIdentity.set(value, scope: vm.automationScope)
                    }
                    if clientIdentityChoice != .claudeCode {
                        Toggle(isOn: $clientIdentityResponses) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("使用 Responses 协议")
                                Text("官方 Codex CLI 走 /responses，API key 模式默认走 /chat/completions。服务端按协议形态判定客户端时，打开这个才像官方客户端。")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .onChange(of: clientIdentityResponses) { value in
                            ProviderClientIdentity.setResponsesProtocol(value, scope: vm.automationScope)
                        }
                    }
                }
            } header: {
                Text("客户端标识")
            } footer: {
                Text("仅对本会话生效，默认关闭。部分服务商不允许第三方客户端接入，开启后由你自行承担账号风险；切换后下一轮请求生效。")
            }
            Section("长任务续接") {
                ForEach(ToolCountAutomationMode.allCases.filter { $0.continuesInNewSession }, id: \.rawValue) { row($0) }
            }
            Section {
                Text("到达设定轮数后，先等本批工具执行完再压缩。无感压缩期间的新回复计入下一段。新会话续接需等待压缩完成。上下文接近容量时可能提前压缩。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let entry = vm.resolveCurrentEntry(),
                   AIChatViewModel.isCodexLimitedModel(entry),
                   vm.toolAutomationMode.isAboveCodexServerLimit(scope: vm.projectSettingsScope, codexTurnLimitApplies: true) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("提示：当前模型走 ChatGPT/Codex 服务端，同一会话约 \(ToolCountAutomationMode.codexServerTurnLimit) 轮后会被服务端停止。你设置的轮次高于这个值，仍按你的设置执行；如需留余量，可改成 \(ToolCountAutomationMode.codexSafeTurnThreshold) 或更低。")
                            .font(.footnote).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("自动执行") { confirmingAutoExecute = true }
                            .font(.footnote.weight(.semibold))
                            .buttonStyle(.borderless)
                            .disabled(vm.isCompacting || vm.toolContinuationBusy)
                    }
                }
                Button("新会话续接") { vm.requestToolContinuation(); dismiss() }
                    .disabled(vm.isCompacting || vm.toolContinuationBusy || vm.toolBoundaryRequestPending)
            }
        }
        .navigationTitle("自压缩设置")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { commitCustomText(); dismiss() } } }
        .onAppear {
            customText = String(projectCustomThreshold)
            if let stored = ProviderClientIdentity.stored(scope: vm.automationScope) {
                clientIdentityChoice = stored
                clientIdentityOn = true
            }
            clientIdentityResponses = ProviderClientIdentity.responsesProtocol(scope: vm.automationScope)
        }
        .onChange(of: vm.projectSettingsScope) { _ in
            editingScope = nil
            customText = String(projectCustomThreshold)
        }
        .onChange(of: projectCustomThreshold) { value in
            if editingScope == nil { customText = String(value) }
        }
        .alert("是否自动帮你执行？", isPresented: $confirmingAutoExecute) {
            Button("自动执行") {
                vm.setToolAutomationMode(.compact65)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("共享此设置的会话将分别在每 \(ToolCountAutomationMode.codexSafeTurnThreshold) 轮模型回复后自动压缩，为服务端约 \(ToolCountAutomationMode.codexServerTurnLimit) 轮的上限预留余量。")
        }
        .onChange(of: customFocused) { focused in
            guard !focused else { return }
            // 失焦时把越界或空值收回到合法区间，避免留下"5"这种半截输入。
            commitCustomText()
        }
    }

    /// [T-compact-custom-input] 输入时只过滤非数字和超长，**不夹下界**：
    /// 范围是 50...999，若输入时就夹，「8」会被立刻改写成「50」，两位数
    /// 永远打不进去。半截输入先原样保留，失焦或点「完成」再收回范围。
    private func sanitize(_ text: String) {
        let digits = ToolCountAutomationMode.inputDigits(text)
        editingScope = vm.projectSettingsScope
        customText = digits
        guard let value = Int(digits) else { return }
        let upper = ToolCountAutomationMode.customRange.upperBound
        if value > upper {
            customText = "\(upper)"
            ToolCountAutomationMode.setCustomThreshold(upper, scope: vm.projectSettingsScope)
            return
        }
        guard ToolCountAutomationMode.customRange.contains(value) else { return }
        ToolCountAutomationMode.setCustomThreshold(value, scope: vm.projectSettingsScope)
    }

    /// 失焦与「完成」共用：空值回默认，越界收回范围并写回输入框。
    private func commitCustomText() {
        guard editingScope == vm.projectSettingsScope else { return }
        editingScope = nil
        let clamped = ToolCountAutomationMode.committedCustomValue(customText)
        ToolCountAutomationMode.setCustomThreshold(clamped, scope: vm.projectSettingsScope)
        customText = "\(clamped)"
    }

    /// 点这一行会把当前项目切到自定义档，再展开键盘。
    private var customRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("自定义轮数").font(.body)
                Spacer(minLength: 8)
                TextField("\(ToolCountAutomationMode.customDefault)", text: Binding(get: { customText }, set: { sanitize($0) }))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 64)
                    .textFieldStyle(.roundedBorder)
                    .focused($customFocused)
                Text("轮").font(.callout).foregroundStyle(.secondary)
                if vm.toolAutomationMode == .custom {
                    Image(systemName: "checkmark").foregroundColor(.accentColor)
                }
            }
            Text(vm.toolAutomationMode == .custom
                 ? "当前生效：每 \(ToolCountAutomationMode.customThreshold(scope: vm.projectSettingsScope)) 轮自动压缩"
                 : "输入数字即切换到自定义（\(ToolCountAutomationMode.customRange.lowerBound)–\(ToolCountAutomationMode.customRange.upperBound) 轮）")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            if vm.toolAutomationMode != .custom { vm.setToolAutomationMode(.custom) }
            customFocused = true
        }
        // 直接点输入框时容器的手势不一定触发；用焦点变化兜底，保证“一输入就切到自定义”。
        .onChange(of: customFocused) { focused in
            guard focused, vm.toolAutomationMode != .custom else { return }
            vm.setToolAutomationMode(.custom)
        }
        .disabled(vm.isCompacting || vm.toolContinuationBusy)
    }
    private func row(_ mode: ToolCountAutomationMode) -> some View {
        Button {
            vm.setToolAutomationMode(mode)
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(mode.title(scope: vm.projectSettingsScope)).font(.body).foregroundStyle(.primary)
                    Text(mode.detail).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if vm.toolAutomationMode == mode { Image(systemName: "checkmark").foregroundColor(.accentColor) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
        }
        .disabled(vm.isCompacting || vm.toolContinuationBusy)
        .accessibilityLabel(mode.title(scope: vm.projectSettingsScope) + "。" + mode.detail)
        .accessibilityValue(vm.toolAutomationMode == mode ? "已选中" : "未选中")
    }
}
