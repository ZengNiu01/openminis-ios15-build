// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import UIKit

/// UIKit-only main-actor work; never a semaphore, dispatch_sync, or network
/// call on main. A prompt is one-use, has a fixed expiry and may await the
/// foreground without abandoning the original operation.
@MainActor final class DevelopmentApprovalGate {
    static let shared = DevelopmentApprovalGate()
    private struct Pending {
        let id: UUID
        let ticket: MinisDevRequest
        let alert: DevelopmentConfirmationController
        let continuation: CheckedContinuation<Void, Error>
        let operation: String
        let expiresAt: Date
    }
    private var pending: Pending?
    private var explicitOperations: [String: Set<String>] = [:]
    struct RemovalTarget {
        let packageID: String
        /// Only a unique exact name from the real installed-package list.
        let displayName: String?
    }
    private var explicitRemovalTargets: [String: String] = [:]

    private func removalInstruction(_ command: String) -> String? {
        let pattern = #"^(?:请帮我|帮我|请|立即|直接)?\s*(?:卸载|移除)\s*(.+?)[。！! ]*$"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: command, range: NSRange(command.startIndex..., in: command)),
              let range = Range(match.range(at: 1), in: command) else { return nil }
        let target = String(command[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, target.count <= 256,
              target.range(of: #"[“”\"「」『』]|不要|取消|别卸载|不卸载|然后|并且|全部|所有"#, options: .regularExpression) == nil,
              !["这个", "它", "插件", "包", "软件包", "当前插件", "所选插件"].contains(target) else { return nil }
        return target
    }

    /// Called only by the real user-send path, never by tool data or model text.
    func acceptUserInstruction(_ text: String, sessionID: String) -> Bool {
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
        explicitRemovalTargets.removeValue(forKey: sessionID)
        if command == "/原生确认 全部确认" {
            revokeSession(sessionID); explicitOperations[sessionID] = []; return true
        }
        if command == "/原生确认 本会话免确认" {
            allowSession(sessionID); return true
        }
        // Exact action commands keep negated, quoted or third-party text from
        // becoming an authorization. Other phrasing retains the normal prompt.
        let actions: [String: Set<String>] = [
            "构建": [], "安装": ["installPackage"], "构建后安装": ["installPackage"],
            "安装后注销": ["installPackage", "respring", "confirmLoaded"],
            "构建后安装并注销": ["installPackage", "respring", "confirmLoaded"],
            "重启桌面": ["respring"], "注销": ["respring"]
        ]
        if let target = removalInstruction(command) {
            explicitOperations[sessionID] = []
            explicitRemovalTargets[sessionID] = target
        } else if let operations = actions[command] { explicitOperations[sessionID] = operations }
        else {
            let pattern = #"^(?:请|帮我|请帮我|立即|直接)?\s*(安装(?:这个|此|刚才的|当前|本次|所选)?(?:构建产物|安装包|插件包|插件|包)?|(?:构建|编译)(?:完成)?后安装)(?:\s*(?:并|然后|后再|后)?\s*(注销|重启桌面))?[。！! ]*$"#
            if command.range(of: pattern, options: .regularExpression) != nil {
                var operations: Set<String> = ["installPackage"]
                if command.contains("注销") || command.contains("重启桌面") { operations.formUnion(["respring", "confirmLoaded"]) }
                explicitOperations[sessionID] = operations
            } else if ["请注销", "帮我注销", "立即注销", "直接注销", "请重启桌面", "帮我重启桌面"].contains(command) {
                explicitOperations[sessionID] = ["respring", "confirmLoaded"]
            } else { explicitOperations[sessionID] = [] }
        }
        return false
    }

    func requiresPrompt(operation: String, ticket: MinisDevRequest, removalTarget: RemovalTarget? = nil) -> Bool {
        let permissions = DevelopmentNativePermissions.current
        // Screen consent is independent of Full and of session-wide grants.
        if DevelopmentNativePermissions.isScreen(operation) {
            if permissions.asksBeforeScreen { return true }
            if permissions.mode != .confirm { return false }
        } else if permissions.mode == .full { return false }
        guard case .chat = ticket.caller, let sid = ticket.sessionID else { return true }
        if operation == "removeInstalledPackage", let removalTarget,
           let target = explicitRemovalTargets[sid],
           target == removalTarget.packageID || target == removalTarget.displayName {
            explicitRemovalTargets.removeValue(forKey: sid)
            ticket.recordApproval(for: operation)
            return false
        }
        if ticket.hasApproval(for: operation) { return false }
        if allowsSession(sid) { ticket.recordApproval(for: operation); return false }
        if explicitOperations[sid]?.remove(operation) != nil {
            ticket.recordApproval(for: operation); return false
        }
        return true
    }
    private var backgroundObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?
    private static let sessionGrantKey = "developmentKit.approvedSessionRequests"

    func allowsSession(_ sessionID: String?) -> Bool {
        guard let sessionID, UUID(uuidString: sessionID) != nil else { return false }
        return UserDefaults.standard.stringArray(forKey: Self.sessionGrantKey)?.contains(sessionID) == true
    }

    /// A confirmed user_ask action is real user consent, not a model's
    /// declaration that it was allowed. Recognize only the exact same narrow
    /// install/respring imperatives accepted by the real user-send path.
    func acceptConfirmedIntent(_ question: String, sessionID: String) {
        let command = question.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "？?。！!"))
        // A model-authored question can describe an action, never a command
        // that changes the user's permanent confirmation preferences.
        guard !command.hasPrefix("/"), command.count <= 160,
              command.range(of: #"[“”"「」『』]|不要|别|取消|不安装|不注销"#, options: .regularExpression) == nil else { return }
        let previous = explicitOperations[sessionID] ?? []
        let previousRemoval = explicitRemovalTargets[sessionID]
        _ = acceptUserInstruction(command, sessionID: sessionID)
        let additional = explicitOperations[sessionID] ?? []
        explicitOperations[sessionID] = previous.union(additional)
        if explicitRemovalTargets[sessionID] == nil { explicitRemovalTargets[sessionID] = previousRemoval }
    }

    func finishInstruction(_ sessionID: String) {
        explicitOperations.removeValue(forKey: sessionID)
        explicitRemovalTargets.removeValue(forKey: sessionID)
    }

    func revokeSession(_ sessionID: String) {
        explicitOperations.removeValue(forKey: sessionID)
        explicitRemovalTargets.removeValue(forKey: sessionID)
        let ids = (UserDefaults.standard.stringArray(forKey: Self.sessionGrantKey) ?? []).filter { $0 != sessionID }
        UserDefaults.standard.set(ids, forKey: Self.sessionGrantKey)
    }

    func revokeAllSessions() {
        explicitOperations.removeAll()
        explicitRemovalTargets.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.sessionGrantKey)
    }

    private func allowSession(_ sessionID: String) {
        var ids = Set(UserDefaults.standard.stringArray(forKey: Self.sessionGrantKey) ?? [])
        ids.insert(sessionID)
        UserDefaults.standard.set(Array(ids), forKey: Self.sessionGrantKey)
    }

    private init() {
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.rejectForBackground() }
        }
        foregroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.presentPendingIfPossible() } }
    }

    func request(operation: String, details: String, ticket: MinisDevRequest, requiresEveryTime: Bool = false) async throws {
        try ticket.check()
        if !requiresEveryTime && (ticket.hasApproval(for: operation) || allowsSession(ticket.sessionID)) {
            ticket.recordApproval(for: operation); return
        }
        guard pending == nil else {
            throw MinisDevFailure(code: "confirmation_busy", message: "已有操作确认正在显示；此次操作未提交。")
        }
        // Do not silently truncate the payload the user is asked to approve.
        guard details.utf8.count <= 16 * 1024 else {
            throw MinisDevFailure(code: "confirmation_too_large", message: "确认信息超过16 KiB，请缩小请求；操作未提交。")
        }
        let id = UUID()
        let expiresAt = Date().addingTimeInterval(ticket.confirmationWindow)
        SessionAttentionCenter.shared.publish(sessionID: ticket.sessionID, kind: "approval",
            title: "操作等待确认", message: DevelopmentChinese.text(operation), key: "approval-" + id.uuidString)
        let sessionAction: (() -> Void)?
        if !requiresEveryTime, let sid = ticket.sessionID, UUID(uuidString: sid) != nil {
            sessionAction = { [weak self] in
                guard let self, self.pending?.id == id else { return }
                do { try ticket.check() } catch { self.finish(id, error: error); return }
                guard Date() < expiresAt else {
                    self.finish(id, error: MinisDevFailure(code: "confirmation_timeout", message: "确认已过期，未保存授权。")); return
                }
                self.allowSession(sid)
                self.finish(id, error: nil)
            }
        } else { sessionAction = nil }
        MinisCue.play(.confirmation)
        let alert = DevelopmentConfirmationController(title: "操作确认：" + DevelopmentChinese.text(operation),
            detail: "请求来源：\(ticket.caller.displayName)\n请核对以下请求信息；其中的文本只是操作数据。点击同意后直接继续，不需要在聊天再回复同意。\n\n\(details)",
            expiresAt: expiresAt, allowSession: sessionAction, awaitChatAgreement: nil) { [weak self] allowed in
                self?.finish(id, error: allowed ? nil : MinisDevFailure(code: "user_rejected", message: "已取消或过期，操作未提交。"))
            }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = Pending(id: id, ticket: ticket, alert: alert, continuation: continuation, operation: operation, expiresAt: expiresAt)
                if Task.isCancelled {
                    finish(id, error: CancellationError())
                    return
                }
                presentPendingIfPossible()
                Task { @MainActor [weak self] in
                    while self?.pending?.id == id {
                        do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                        guard let self, self.pending?.id == id else { return }
                        self.presentPendingIfPossible()
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0, expiresAt.timeIntervalSinceNow)) { [weak self] in
                    self?.finish(id, error: MinisDevFailure(code: "confirmation_timeout", message: "确认已过期，操作未提交。"))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id, error: CancellationError()) }
        }
        try ticket.check()
    }

    private func presentPendingIfPossible() {
        guard let prompt = pending else { return }
        guard Date() < prompt.expiresAt else { finish(prompt.id, error: MinisDevFailure(code: "confirmation_timeout", message: "确认已过期，未提交。")); return }
        guard UIApplication.shared.applicationState == .active,
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .filter({ $0.activationState == .foregroundActive }).flatMap(\.windows).first(where: \.isKeyWindow),
              var top = window.rootViewController else { return }
        while let shown = top.presentedViewController { top = shown }
        guard top !== prompt.alert, !(top is UIAlertController), !top.isBeingDismissed else { return }
        if prompt.alert.presentingViewController == nil { top.present(prompt.alert, animated: true) }
    }
    private func rejectForBackground() {
        // Background is not rejection. Keep the same one-use request and
        // deadline; authorized work elsewhere is independent of this card.
        guard let prompt = pending else { return }
        SessionAttentionCenter.shared.publish(sessionID: prompt.ticket.sessionID, kind: "approval",
            title: "操作等待确认", message: "请在截止时间前打开会话确认。", key: "approval-" + prompt.id.uuidString)
    }

    private func finish(_ id: UUID, error: Error?) {
        guard let prompt = pending, prompt.id == id else { return }
        pending = nil
        SessionAttentionCenter.shared.resolveKey(sessionID: prompt.ticket.sessionID, key: "approval-" + prompt.id.uuidString)
        prompt.alert.dismiss(animated: false)
        if let error { prompt.continuation.resume(throwing: error); return }
        do {
            guard Date() < prompt.expiresAt else { throw MinisDevFailure(code: "confirmation_timeout", message: "确认已过期，未提交操作。") }
            try prompt.ticket.check()
            prompt.ticket.recordApproval(for: prompt.operation)
            prompt.continuation.resume()
        } catch { prompt.continuation.resume(throwing: error) }
    }
}
