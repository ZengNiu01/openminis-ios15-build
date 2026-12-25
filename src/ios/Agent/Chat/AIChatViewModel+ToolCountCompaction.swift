import Foundation
import SwiftUI
import UIKit

/// Uses exactly the active tool-block filter displayed by FloatingToolBar.
/// Batches finish before this is checked; 89 + a three-tool batch may reach 92.
extension AIChatViewModel {
    // The floating bar and every automation mode consume this exact array.
    // Its count is the denominator in the visible position/total indicator.
    var toolPreviewBlocks: [AssistantBlock] {
        messages.filter { $0.role == .assistant && !$0.isCompactedHistory }
            .flatMap { $0.blocks.filter { $0.toolStatus != nil } }
    }
    var activeToolPreviewCount: Int { toolPreviewBlocks.count }
    var totalToolCount: Int {
        messages.filter { $0.role == .assistant }.reduce(0) { $0 + $1.blocks.filter { $0.toolStatus != nil }.count }
    }
    /// [T-compact-turn-limit] 自动压缩用的计数口径：本段内模型回复的轮次。
    ///
    /// 用 assistant 消息数而不是工具块数，是因为 Codex / ChatGPT 后端按
    /// 「模型回复轮次」统计并在第 100 轮直接停会话；工具块数与它不是同一口径，
    /// 会导致本地阈值永远晚于服务端上限。
    ///
    /// [T-compact-seamless] 归零靠「成功压缩时记下的基线」，不靠 UI 分隔线：
    /// 无感压缩刻意不插分隔线、不动界面，若用分隔线计数就会一直满足阈值、
    /// 反复压缩。基线随会话持久化，重启后仍然正确。
    var assistantTotalCount: Int {
        messages.reduce(0) { $0 + ($1.role == .assistant ? 1 : 0) }
    }

    var modelReplyTurnCount: Int {
        let baseline = ToolCountAutomationMode.turnBaseline(scope: automationScope)
        let sinceBaseline = assistantTotalCount - baseline
        if sinceBaseline >= 0, baseline > 0 { return sinceBaseline }
        // 老会话没有基线：退回按最后一次压缩分隔线计数。
        var start = messages.startIndex
        if let divider = messages.lastIndex(where: { $0.role == .compactDivider }) {
            start = messages.index(after: divider)
        }
        guard start < messages.endIndex else { return 0 }
        return messages[start...].reduce(0) { $0 + ($1.role == .assistant ? 1 : 0) }
    }

    /// 成功压缩后把基线推到当前总条数，等于把这一段轮次归零。
    func rebaseTurnCount() {
        ToolCountAutomationMode.setTurnBaseline(assistantTotalCount, scope: automationScope)
    }
    /// 被压缩进历史、界面上已折叠的轮次仍计入服务端统计，所以上面不再排除
    /// `isCompactedHistory`。这里显式保留一个带说明的别名，避免调用方误用
    /// 只统计活跃轮次。
    var serverTurnCount: Int { modelReplyTurnCount }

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
            return diagnostic
        }
        return "此前工具次数压缩未完成，本会话已跳过后续自动压缩；可继续任务，或手动压缩、重新选择自动模式后重试。"
    }
    func preserveToolCountCompactionDiagnostic() {
        guard let sessionId, let toolCountCompactionSkipNotice else { return }
        UserDefaults.standard.set(toolCountCompactionSkipNotice, forKey: "toolAutomation.skipDiagnostic.\(sessionId)")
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
    /// [T-compact-per-session] 设置的作用范围。会话已有 id 用它；草稿用 draftId；
    /// 都还没有时用固定占位，保证同一个未保存会话内部一致。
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
    func startSeamlessCompaction(anchor: UUID) {
        guard !isCompacting, !seamlessCompactionScheduled else { return }
        seamlessCompactionScheduled = true
        // [T-compact-seamless] 挂到 compactTask，Stop/切会话的取消逻辑才找得到它；
        // 否则用户按停止后后台摘要仍会继续调用模型。
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.seamlessCompactionScheduled = false }
            await self.compactBefore(anchor, allowDuringProcessing: true, seamless: true)
            // [T-compact-seamless] 失败要与阻塞路径一致：抑制本会话后续自动压缩，
            // 否则计数仍满足阈值，每个批次都会重试一次失败摘要。
            //
            // [T-compact-noop-not-failure] "无事可做"（边界前的历史已被上一个摘要
            // 覆盖、或没有新的活跃消息）不算失败：什么都不做正是正确结果。把它当
            // 失败会让用户看到"后台无感压缩未完成，已暂停自动压缩"，而实际上一次
            // 都没错。按成功处理，并把轮次基线推到当前值，否则计数仍满足阈值，
            // 之后每个批次都会再做一次同样空转的尝试。
            if self.compactProgressCommitted {
                self.resetToolCountCompactionSuppression()
            } else if self.lastCompactAttemptWasNoOp {
                self.rebaseTurnCount()
                self.resetToolCountCompactionSuppression()
                self.lastCompactAttemptDiagnostic = nil
            } else if !self.lastCompactAttemptWasCancelled {
                self.toolCountAutomaticCompactionSuppressed = true
                self.toolCountCompactionSkipNotice =
                    "后台无感压缩未完成，已暂停本会话的自动压缩。可手动压缩，或重新选择自动模式后重试。\n\n诊断详情：\n"
                    + (self.lastCompactAttemptDiagnostic ?? "摘要标记未更新。")
                self.preserveToolCountCompactionDiagnostic()
                // [T-compact-seamless] 横幅可能已自动消失，补一条应用内提示，
                // 否则用户不知道自动压缩已经停了。
                self.transientNotice = "后台压缩未完成，本会话已暂停自动压缩；可手动压缩后恢复。"
                // [T-compact-seamless] 横幅会自动消失，在会话列表行上留一个标记，
                // 让用户稍后回来也能看出这个会话的自动压缩已停。
                if let sid = self.sessionId {
                    SessionBadgeStore.shared.pushFront(.paused, for: sid)
                }
            }
        }
        compactTask = task
    }

    func setToolAutomationMode(_ mode: ToolCountAutomationMode) {
        resetToolCountCompactionSuppression()
        toolAutomationMode = mode
        // 只写本会话的键，不写全局默认：改设置不影响其它会话，新会话从关闭开始。
        UserDefaults.standard.set(mode.rawValue,
                                  forKey: ToolCountAutomationMode.modeKey(scope: automationScope))
        if mode == .off { toolContinuationPending = false }
    }
    func requestToolContinuation() {
        guard !isCompacting, !toolContinuationBusy else { return }
        resetToolCountCompactionSuppression()
        toolContinuationPending = true
        if !isProcessing {
            startCompactTask(origin: .slashCommand) { [self] in
                do { _ = try await compactToolCountBoundaryIfNeeded() }
                catch { appendSystemInfo(error.localizedDescription, icon: "exclamationmark.triangle") }
            }
        } else { transientNotice = "已安排新会话续接，当前处理完成后执行。" }
    }
    func requestToolbarCompaction() {
        guard !isCompacting, !toolContinuationBusy else { return }
        resetToolCountCompactionSuppression()
        if isProcessing {
            toolCountManualCompactPending = true
            transientNotice = "已安排手动压缩，当前处理完成后执行。"
        } else { compactAll() }
    }
    /// Called only at completed request/tool-batch boundaries, never during tool execution.
    /// Tool count is a convenience threshold, not a context-capacity limit. A failed
    /// optional summary keeps this loop/history intact; the normal context guard still applies.
    func compactToolCountBoundaryIfNeeded() async throws -> Bool {
        // [T-compact-turn-limit] 阈值按模型回复轮次判断；模型带 100 轮服务端上限时
        // 使用被钳制后的安全值（85），否则服务端会先停会话。
        let codexLimit = resolveCurrentEntry().map(Self.isCodexLimitedModel) ?? false
        let threshold = toolAutomationMode.effectiveThreshold(scope: automationScope, codexTurnLimitApplies: codexLimit)
        let automaticAllowed = !toolCountAutomaticCompactionSuppressed
        let turnThresholdHit = threshold.map { serverTurnCount >= $0 } ?? false
        // [T-compact-context-trigger] 第二个阈值：上下文接近模型窗口时也要压。
        // 轮次是用户设的软限制，窗口是硬限制，两者取先到者。
        let contextNearFull = automaticAllowed && contextNearCompactionThreshold()
        guard !isCompacting, !seamlessCompactionScheduled, !toolContinuationBusy, !isHelper,
              toolCountManualCompactPending || toolContinuationPending
                || (automaticAllowed && (turnThresholdHit || contextNearFull))
        else { return false }
        try Task.checkCancellation()
        if userDidCancel { throw CancellationError() }
        guard let anchor = messages.last(where: {
            $0.role != .compactDivider && $0.role != .systemInfo && !$0.isCompactedHistory
        })?.id else { return false }
        let continueAfter = !toolCountManualCompactPending && (toolContinuationPending || toolAutomationMode.continuesInNewSession)
        let mode = toolAutomationMode
        let wasAutomatic = !toolCountManualCompactPending && !toolContinuationPending
        toolCountManualCompactPending = false
        toolContinuationPending = false
        toolContinuationBusy = continueAfter
        defer { toolContinuationBusy = false }

        // [T-compact-seamless] 自动档且不续接：压缩放到后台跑，循环立刻继续。
        // 只有手动压缩、或需要新会话续接时才等它完成（这两种本来就要等结果）。
        // [T-compact-seamless] 只有前台才走无感：后台切走时仍用默认（阻塞）压缩。
        // 此刻已开始的阻塞压缩不会因为切回前台而改成无感，下次触发才重新判断。
        if wasAutomatic, !continueAfter,
           ToolCountAutomationMode.seamless(scope: automationScope),
           UIApplication.shared.applicationState == .active {
            startSeamlessCompaction(anchor: anchor)
            return false
        }

        let before = cachedLatestMarker?.id
        await compactBefore(anchor, allowDuringProcessing: true)
        try Task.checkCancellation()
        if userDidCancel || lastCompactAttemptWasCancelled { throw CancellationError() }
        // [T-compact-noop-not-failure] 没有新内容可压（上一个摘要已覆盖到边界、
        // 或边界前没有活跃消息）是正常状态，不是失败：不该永久关掉本会话的自动
        // 压缩，也不该弹"压缩未完成"。推一次轮次基线让阈值归零即可。
        if lastCompactAttemptWasNoOp, cachedLatestMarker?.id == before {
            rebaseTurnCount()
            resetToolCountCompactionSuppression()
            clearCompactStatusRows()
            lastCompactAttemptDiagnostic = nil
            return false
        }
        guard cachedLatestMarker?.id != before else {
            toolCountAutomaticCompactionSuppressed = true
            toolCountCompactionSkipNotice = "工具次数压缩未完成，已跳过本会话的后续自动压缩，自动继续当前任务。自动模式保持为「\(mode.title(scope: automationScope))」。可手动压缩或重新选择自动模式后重试。\n\n诊断详情：\n" +
                (lastCompactAttemptDiagnostic ?? "摘要标记未更新；原有会话历史和已执行工具保持不变。")
            preserveToolCountCompactionDiagnostic()
            // The failed loading/status row belongs to this optional attempt, not
            // a turn failure. Its full diagnostic is retained by the notice above.
            clearCompactStatusRows()
            transientNotice = "已跳过工具次数自动压缩，自动继续当前会话。"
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
            .accessibilityLabel("自动处理：" + vm.toolAutomationMode.title(scope: vm.automationScope))
            .sheet(isPresented: $showModes) {
                MinisNavigationStack { ToolAutomationModeSheet(vm: vm) }
            }
            Text("/").foregroundStyle(ChatColors.secondaryText)
            Button { vm.requestToolbarCompaction() } label: { Text("手动").foregroundStyle(ChatColors.secondaryText) }
                .disabled(vm.isCompacting || vm.toolCountManualCompactPending)
                .accessibilityLabel("手动压缩一次")
        }
        .font(.system(size: 10))
        .buttonStyle(.plain)
        .fixedSize()
    }
}

/// System UIMenu subtitles truncate after two lines. A real list makes the
/// entire explanation readable at Dynamic Type sizes on iOS15 and later.
@MainActor private struct ToolAutomationModeSheet: View {
    @ObservedObject var vm: AIChatViewModel
    @Environment(\.dismiss) private var dismiss
    // [T-tool-compact-custom] 自定义轮数的输入状态。
    @State private var customText = ""
    @FocusState private var customFocused: Bool
    /// [T-compact-auto-execute] 橙色提示里的「自动执行」确认。
    @State private var confirmingAutoExecute = false
    /// [T-compact-seamless] 无感压缩开关。默认关闭＝现有行为。
    @State private var seamlessEnabled = false

    var body: some View {
        List {
            Section {
                row(.off)
            }
            Section("当前会话自动压缩") {
                Toggle(isOn: $seamlessEnabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("无感压缩")
                        Text(seamlessEnabled
                             ? "到阈值后在后台压缩：会话照常继续，顶部横幅显示用时与预计剩余。"
                             : "关闭时为现有行为：等压缩完成再继续。")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .onChange(of: seamlessEnabled) { value in
                    ToolCountAutomationMode.setSeamless(value, scope: vm.automationScope)
                }
                customRow
                ForEach(ToolCountAutomationMode.allCases.filter {
                    !$0.continuesInNewSession && $0 != .off && $0 != .custom
                }, id: \.rawValue) { row($0) }
            }
            Section("长任务续接") {
                ForEach(ToolCountAutomationMode.allCases.filter { $0.continuesInNewSession }, id: \.rawValue) { row($0) }
            }
            Section {
                Text("当前会话模型已回复 \(vm.serverTurnCount) 轮（上限 \(ToolCountAutomationMode.codexServerTurnLimit) 轮）。所有档位都按模型回复轮次计算，达到阈值后等当前工具批次结束再压缩，避免中断正在执行的操作。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let entry = vm.resolveCurrentEntry(),
                   AIChatViewModel.isCodexLimitedModel(entry),
                   vm.toolAutomationMode.isAboveCodexServerLimit(scope: vm.automationScope, codexTurnLimitApplies: true) {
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
                    .disabled(vm.toolContinuationBusy || vm.isCompacting)
            }
        }
        .navigationTitle("自动压缩与续接")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
        .onAppear {
            customText = "\(ToolCountAutomationMode.customThreshold(scope: vm.automationScope))"
            seamlessEnabled = ToolCountAutomationMode.seamless(scope: vm.automationScope)
        }
        .onChange(of: customText) { text in sanitize(text) }
        .alert("是否自动帮你执行？", isPresented: $confirmingAutoExecute) {
            Button("自动执行") {
                // 本会话改为每 85 轮自动压缩：在服务端 100 轮上限前留出摘要与后续回复的余量。
                vm.setToolAutomationMode(.compact85)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将在本会话每 \(ToolCountAutomationMode.codexSafeTurnThreshold) 轮模型回复后自动压缩一次，避免被服务端 \(ToolCountAutomationMode.codexServerTurnLimit) 轮上限提前停掉。只影响当前会话。")
        }
        .onChange(of: customFocused) { focused in
            guard !focused else { return }
            // 失焦时把越界或空值收回到合法区间，避免留下"5"这种半截输入。
            let value = Int(customText) ?? ToolCountAutomationMode.customDefault
            let clamped = min(ToolCountAutomationMode.customRange.upperBound,
                              max(ToolCountAutomationMode.customRange.lowerBound, value))
            ToolCountAutomationMode.setCustomThreshold(clamped, scope: vm.automationScope)
            customText = "\(clamped)"
        }
    }

    /// 只能输数字、最多三位，超范围立刻夹回；输入即写入，不用按确认。
    private func sanitize(_ text: String) {
        let digits = String(text.filter(\.isNumber).prefix(3))
        if digits != text { customText = digits }
        guard let value = Int(digits) else { return }
        let clamped = min(ToolCountAutomationMode.customRange.upperBound,
                          max(ToolCountAutomationMode.customRange.lowerBound, value))
        if clamped != value { customText = "\(clamped)" }
        ToolCountAutomationMode.setCustomThreshold(clamped, scope: vm.automationScope)
    }

    /// 点这一行会把当前会话切到自定义档，再展开键盘。
    private var customRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("自定义轮数").font(.body)
                Spacer(minLength: 8)
                TextField("\(ToolCountAutomationMode.customDefault)", text: $customText)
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
                 ? "当前生效：每 \(ToolCountAutomationMode.customThreshold(scope: vm.automationScope)) 轮自动压缩"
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
                    Text(mode.title(scope: vm.automationScope)).font(.body).foregroundStyle(.primary)
                    Text(mode.detail).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if vm.toolAutomationMode == mode { Image(systemName: "checkmark").foregroundColor(.accentColor) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
        }
        .disabled(vm.isCompacting || vm.toolContinuationBusy)
        .accessibilityLabel(mode.title(scope: vm.automationScope) + "。" + mode.detail)
        .accessibilityValue(vm.toolAutomationMode == mode ? "已选中" : "未选中")
    }
}
