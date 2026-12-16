import Foundation
import Combine

/// Scheduling is independent of the native engine's Strict/Relaxed/Full permissions.
enum ChatExecutionMode: String, CaseIterable, Identifiable {
    case auto, step, plan
    var id: String { rawValue }
    var title: String {
        switch self { case .auto: return "自动执行"; case .step: return "手动逐步"; case .plan: return "仅规划" }
    }
    var description: String {
        switch self {
        case .auto: return "按现有流程自动调用工具；原有系统权限与原生确认仍然有效。切换从下一次工具调用生效。"
        case .step: return "每一个工具执行前等待你点继续；一次继续只执行当前一项，完成后再确认下一项。停止可取消等待，原生 Full 权限不会跳过逐步确认。"
        case .plan: return "只分析并给出计划，所有工具（含读取、文件、命令和原生操作）均不执行，不提交设备修改。切换不撤销或重放已提交的原生事务。"
        }
    }
}

enum ChatThinkingStyle: String, CaseIterable, Identifiable {
    case userDefault, automatic
    var id: String { rawValue }
    var title: String { self == .userDefault ? "默认" : "自动" }
    var description: String {
        self == .userDefault
            ? "每次请求遵循你现有思考等级选择器的设置，不覆盖用户档位，不更换模型或权限。当前已发出的请求保持原快照。"
            : "每次对话模型请求根据任务复杂度、工具错误和推进阶段，在当前模型支持的等级内选择思考强度。不覆盖用户档位、不更换模型或权限；压缩等辅助请求沿用原设置。当前请求保持原快照。"
    }
}

@MainActor
final class ChatExecutionControl: ObservableObject {
    static let shared = ChatExecutionControl()

    struct PendingStep: Identifiable {
        let id: UUID
        let toolID: String
        let toolName: String
        let title: String
    }
    enum GateError: LocalizedError {
        case planning
        var errorDescription: String? {
            "仅规划模式：此工具未执行，没有提交命令、文件读写或原生请求。请直接给出计划；用户切换执行模式后才能执行。"
        }
    }
    private struct Waiter {
        let step: PendingStep
        let continuation: CheckedContinuation<UUID?, Error>
    }
    @Published private var modes: [String: ChatExecutionMode] = [:]
    @Published private var styles: [String: ChatThinkingStyle] = [:]
    @Published private var queues: [String: [Waiter]] = [:]
    @Published private var active: [String: UUID] = [:]
    private var cancelledSessions = Set<String>()
    private init() {}

    func mode(for sessionID: String) -> ChatExecutionMode { modes[sessionID] ?? .auto }
    func style(for sessionID: String) -> ChatThinkingStyle { styles[sessionID] ?? .userDefault }
    func style(for vm: AIChatViewModel) -> ChatThinkingStyle { style(for: vm.executionControlSessionID) }
    func selectedStyle(for vm: AIChatViewModel) -> ChatThinkingStyle? { style(for: vm) }

    struct ThinkingSelection {
        let level: ThinkingLevel
        let reason: String
    }
    @Published private var selections: [String: ThinkingSelection] = [:]
    func lastSelection(for sessionID: String) -> ThinkingSelection? { selections[sessionID] }
    func selectionDescription(for vm: AIChatViewModel) -> String {
        if style(for: vm) == .userDefault { return "默认：遵循用户设置（\(vm.currentThinkingLevel.displayName)）" }
        guard let selection = selections[vm.executionControlSessionID] else { return "自动：下一次模型请求时按任务与阶段选择，用户档位保持不变。" }
        return "自动：\(selection.level.displayName) · \(selection.reason)"
    }

    /// Returns a per-request value only; never writes inference config or changes routing.
    func effectiveThinkingLevel(for vm: AIChatViewModel, entry: ModelEntry?, messages: [AgentMessage], userLevel: ThinkingLevel) -> ThinkingLevel {
        let sid = vm.executionControlSessionID
        guard style(for: sid) == .automatic else { return userLevel }
        guard let entry else {
            selections[sid] = ThinkingSelection(level: userLevel, reason: "未解析模型能力，沿用用户设置")
            return userLevel
        }
        let levels = entry.selectableThinkingLevels.sorted()
        guard entry.model.supportsReasoning != false, entry.effectiveMaxThinkingLevel != .off, !levels.isEmpty else {
            selections[sid] = ThinkingSelection(level: .off, reason: "当前模型无需可调思考档位，正常继续请求")
            return .off
        }
        let task = messages.last(where: { $0.role == .user && $0.parts.contains { if case .text = $0 { return true }; return false } })?
            .parts.compactMap { if case .text(let text) = $0 { return text }; return nil }.joined(separator: " ").lowercased() ?? ""
        let recentParts = messages.suffix(8).flatMap(\.parts)
        let failed = recentParts.contains { if case .toolResult(_, _, _, let isError, _, _, _, _, _) = $0 { return isError }; return false }
        let toolCount = recentParts.filter { if case .toolUse = $0 { return true }; return false }.count
        let complex = task.count > 900 || ["调试", "架构", "重构", "并发", "推导", "证明", "迁移", "排查", "debug", "refactor", "architecture", "migration", "race condition", "prove"].contains(where: task.contains)
        let target: ThinkingLevel = failed || complex ? .high : (toolCount > 0 || task.count > 180 ? .medium : .low)
        let chosen = levels.last(where: { $0 <= target }) ?? levels[0]
        let reason = levels.count == 1 ? "模型仅支持一个可调等级" : (failed ? "近期工具出错，需要分析恢复" : (complex ? "任务包含复杂实现或分析" : (target == .medium ? "多步骤任务或工具推进阶段" : "简短任务或直接回答")))
        selections[sid] = ThinkingSelection(level: chosen, reason: reason)
        return chosen
    }
    func pending(for sessionID: String) -> [PendingStep] { (queues[sessionID] ?? []).map(\.step) }
    func canApproveOnce(for sessionID: String) -> Bool {
        active[sessionID] == nil && !(queues[sessionID] ?? []).isEmpty && !cancelledSessions.contains(sessionID)
    }

    func setMode(_ mode: ChatExecutionMode, for sessionID: String) {
        modes[sessionID] = mode
        guard mode != .step else { return }
        let waiters = queues.removeValue(forKey: sessionID) ?? []
        for waiter in waiters {
            if mode == .auto { waiter.continuation.resume(returning: nil) }
            else { waiter.continuation.resume(throwing: GateError.planning) }
        }
    }

    /// Both preferences remain usable even when the model has no adjustable reasoning.
    /// In that case automatic sends Off and describes that capability in the selection receipt.
    func capabilities(for vm: AIChatViewModel) -> [ChatThinkingStyle: String] { [:] }

    @discardableResult
    func setStyle(_ style: ChatThinkingStyle, vm: AIChatViewModel) -> String? {
        styles[vm.executionControlSessionID] = style
        selections.removeValue(forKey: vm.executionControlSessionID)
        return nil
    }

    /// A click is never banked and cannot approve a second tool while one is still executing.
    func approveOnce(for sessionID: String) {
        guard active[sessionID] == nil, !cancelledSessions.contains(sessionID),
              var waiters = queues[sessionID], !waiters.isEmpty else { return }
        let waiter = waiters.removeFirst()
        active[sessionID] = waiter.step.id
        queues[sessionID] = waiters
        waiter.continuation.resume(returning: waiter.step.id)
    }

    func cancelPending(for sessionID: String) {
        cancelledSessions.insert(sessionID)
        let waiters = queues.removeValue(forKey: sessionID) ?? []
        for waiter in waiters { waiter.continuation.resume(throwing: CancellationError()) }
    }

    func beginRun(for sessionID: String) { cancelledSessions.remove(sessionID) }
    func finishRun(for sessionID: String) {
        cancelPending(for: sessionID)
        active.removeValue(forKey: sessionID)
    }
    func migrate(from oldID: String, to newID: String) {
        guard oldID != newID else { return }
        if let mode = modes.removeValue(forKey: oldID), modes[newID] == nil { modes[newID] = mode }
        if let style = styles.removeValue(forKey: oldID), styles[newID] == nil { styles[newID] = style }
        // Draft promotion happens before tool dispatch. Never transplant an in-flight permit.
        cancelPending(for: oldID)
    }

    /// Called immediately before the shared switch that dispatches every tool, native included.
    func waitBeforeTool(sessionID: String, toolID: String, toolName: String, title: String) async throws -> UUID? {
        try Task.checkCancellation()
        guard !cancelledSessions.contains(sessionID) else { throw CancellationError() }
        switch mode(for: sessionID) {
        case .auto: return nil
        case .plan: throw GateError.planning
        case .step: break
        }
        let token = UUID()
        let permit: UUID? = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled || cancelledSessions.contains(sessionID) {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let step = PendingStep(id: token, toolID: toolID, toolName: toolName,
                    title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? toolName : title)
                queues[sessionID, default: []].append(Waiter(step: step, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor in self.cancelWaiter(token, sessionID: sessionID) }
        }
        do {
            try Task.checkCancellation()
            guard !cancelledSessions.contains(sessionID) else { throw CancellationError() }
            if mode(for: sessionID) == .plan { throw GateError.planning }
        } catch {
            complete(permit, for: sessionID)
            throw error
        }
        // Auto may have released this waiter and the user may have switched
        // straight back to Step before its task resumed. Re-enter rather than
        // treating an automatic release as a one-use user approval.
        if permit == nil, mode(for: sessionID) == .step {
            return try await waitBeforeTool(sessionID: sessionID, toolID: toolID, toolName: toolName, title: title)
        }
        return permit
    }

    func complete(_ permit: UUID?, for sessionID: String) {
        if let permit, active[sessionID] == permit { active.removeValue(forKey: sessionID) }
    }
    private func cancelWaiter(_ token: UUID, sessionID: String) {
        guard var waiters = queues[sessionID], let index = waiters.firstIndex(where: { $0.step.id == token }) else { return }
        let waiter = waiters.remove(at: index)
        queues[sessionID] = waiters
        waiter.continuation.resume(throwing: CancellationError())
    }

    func promptFragment(for sessionID: String) -> String {
        switch mode(for: sessionID) {
        case .auto: return ""
        case .step: return "\n\n<execution-mode>Manual step mode: the application waits for one explicit Continue per tool. Submit tools only as needed; never claim a waiting call has executed. Native Full permission does not bypass this scheduling gate.</execution-mode>"
        case .plan: return "\n\n<execution-mode>Planning only. Give an actionable plan in text. Do not call any tools, including reads, delegates, shell/file or native operations: execution is blocked by the application. Do not claim to have inspected or modified the device. Previously submitted native transactions are not cancelled or replayed by a mode change.</execution-mode>"
        }
    }
}

extension AIChatViewModel {
    var executionControlSessionID: String { sessionId ?? "execution-draft-\(vmInstanceId)" }
}
