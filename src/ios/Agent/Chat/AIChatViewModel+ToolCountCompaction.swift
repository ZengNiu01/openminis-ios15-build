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
    func setToolAutomationMode(_ mode: ToolCountAutomationMode) {
        resetToolCountCompactionSuppression()
        toolAutomationMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "toolAutomation.defaultMode")
        if let sessionId { UserDefaults.standard.set(mode.rawValue, forKey: "toolAutomation.mode.\(sessionId)") }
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
        guard !isCompacting, !toolContinuationBusy, !isHelper,
              toolCountManualCompactPending || toolContinuationPending || (!toolCountAutomaticCompactionSuppressed && (toolAutomationMode.threshold.map { activeToolPreviewCount >= $0 } ?? false))
        else { return false }
        try Task.checkCancellation()
        if userDidCancel { throw CancellationError() }
        guard let anchor = messages.last(where: {
            $0.role != .compactDivider && $0.role != .systemInfo && !$0.isCompactedHistory
        })?.id else { return false }
        let continueAfter = !toolCountManualCompactPending && (toolContinuationPending || toolAutomationMode.continuesInNewSession)
        let mode = toolAutomationMode
        toolCountManualCompactPending = false
        toolContinuationPending = false
        toolContinuationBusy = continueAfter
        defer { toolContinuationBusy = false }
        let before = cachedLatestMarker?.id
        await compactBefore(anchor, allowDuringProcessing: true)
        try Task.checkCancellation()
        if userDidCancel || lastCompactAttemptWasCancelled { throw CancellationError() }
        guard cachedLatestMarker?.id != before else {
            toolCountAutomaticCompactionSuppressed = true
            toolCountCompactionSkipNotice = "工具次数压缩未完成，已跳过本会话的后续自动压缩，自动继续当前任务。自动模式保持为「\(mode.title)」。可手动压缩或重新选择自动模式后重试。\n\n诊断详情：\n" +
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
            .accessibilityLabel("自动处理：" + vm.toolAutomationMode.title)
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
    var body: some View {
        List {
            Section {
                row(.off)
            }
            Section("当前会话自动压缩") {
                ForEach(ToolCountAutomationMode.allCases.filter { !$0.continuesInNewSession && $0 != .off }, id: \.rawValue) { row($0) }
            }
            Section("长任务续接") {
                ForEach(ToolCountAutomationMode.allCases.filter { $0.continuesInNewSession }, id: \.rawValue) { row($0) }
            }
            Section {
                Text("当前工具栏总数：\(vm.activeToolPreviewCount)。所有次数和轮次均按工具栏右侧分母判断；左侧仅是正在查看第几个工具。达到或超过阈值后，等待当前工具批次结束再压缩，避免中断正在执行的操作。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("新会话续接") { vm.requestToolContinuation(); dismiss() }
                    .disabled(vm.toolContinuationBusy || vm.isCompacting)
            }
        }
        .navigationTitle("自动压缩与续接")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
    }
    private func row(_ mode: ToolCountAutomationMode) -> some View {
        Button {
            vm.setToolAutomationMode(mode)
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(mode.title).font(.body).foregroundStyle(.primary)
                    Text(mode.detail).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if vm.toolAutomationMode == mode { Image(systemName: "checkmark").foregroundColor(.accentColor) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
        }
        .disabled(vm.isCompacting || vm.toolContinuationBusy)
        .accessibilityLabel(mode.title + "。" + mode.detail)
        .accessibilityValue(vm.toolAutomationMode == mode ? "已选中" : "未选中")
    }
}
