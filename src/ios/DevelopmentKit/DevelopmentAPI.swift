// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Darwin
import ApelinCore
import ApelinProtocol

/// A typed UI facade over the exact same validated, approval-bound runtime as minis-dev.
/// No view talks directly to apelind or treats a returned task as completion.
@MainActor enum DevelopmentAPI {
    static func send<R: OperationRequest>(_ request: R) async throws -> R.Response {
        try await send(request, inputURL: nil)
    }

    static func send<R: OperationRequest>(_ request: R, inputURL: URL?) async throws -> R.Response {
        let encoded = try JSONCoding.encode(request)
        let payload = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] ?? [:]
        let value = try await sendRaw(operation: R.operation.rawValue, payload: payload, inputURL: inputURL)
        return try JSONCoding.decode(R.Response.self, from: JSONSerialization.data(withJSONObject: value))
    }

    static func sendRaw(operation: String, payload: [String: Any]) async throws -> [String: Any] {
        try await sendRaw(operation: operation, payload: payload, inputURL: nil)
    }

    /// [T-devkit-spawn] 引擎不在当前 bootstrap 域时，app 自己把 daemon 拉起来再试一次。
    ///
    /// TrollStore 版 app 在 gui/501，deb 的 launchd 服务落在 user/501，两者端口表
    /// 不互通 —— 所有调用都会得到 backendUnavailable。这里只在这种传输层失败上做
    /// 一次恢复：拉起同域 daemon，成功则重试一次。其他错误（业务错误、取消、超时）
    /// 原样抛出，不掩盖真实原因。
    static func sendRaw(operation: String, payload: [String: Any], inputURL: URL?) async throws -> [String: Any] {
        do {
            return try await sendRawOnce(operation: operation, payload: payload, inputURL: inputURL)
        } catch let error as MinisDevFailure
            where ["backendUnavailable", "unavailable"].contains(error.code) {
            guard await NativeEngineBootstrap.ensureRunning() else { throw error }
            return try await sendRawOnce(operation: operation, payload: payload, inputURL: inputURL)
        }
    }

    /// 一次真实请求。`NativeEngineBootstrap.probe` 也用它，因此这里不能再触发恢复。
    static func sendRawOnce(operation: String, payload: [String: Any], inputURL: URL?) async throws -> [String: Any] {
        try Task.checkCancellation()
        let bytes = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        guard let text = String(data: bytes, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        let input: OwnedDescriptor?
        var accessed = false
        if let url = inputURL {
            guard ["sdkImport", "toolchainSetup", "transferImport", "transferInspect"].contains(operation), url.isFileURL else {
                throw MinisDevFailure(code: "bad_input", message: "文件仅用于 SDK、工具链或项目导入。")
            }
            accessed = url.startAccessingSecurityScopedResource()
            let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            guard descriptor >= 0 else {
                if accessed { url.stopAccessingSecurityScopedResource() }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            input = OwnedDescriptor(adopting: descriptor)
        } else { input = nil }
        defer { if accessed { inputURL?.stopAccessingSecurityScopedResource() } }
        let ticket = MinisDevRequest(cli: false)
        // Respring ends Minis (SpringBoard restarts), so warn first with the
        // warning family: red outline, dedicated cue, and a real chance to see
        // why the screen is about to disappear.
        let isRespring = operation == "respring"
            || (operation == "confirmLoaded" && (payload["trigger"] as? String) == "respring")
        if isRespring {
            SessionAttentionCenter.shared.publish(
                sessionID: nil, kind: "respringPrepared",
                title: "准备注销 SpringBoard",
                message: "即将重启桌面以应用更改。注销期间 Minis 会被系统结束；完成后请重新打开 Minis。",
                key: "respring-prepared", system: true, duration: 7)
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + ticket.lifetimeSeconds) { ticket.expireAttempt() }
        // Structured await preserves cancellation through the confirmation and
        // actual XPC dispatch permit; no detached UI mutation after dismissal.
        let envelope: NSDictionary = await withTaskCancellationHandler {
            await DevelopmentRuntime.shared.executeRecovering(operation: operation, json: text, input: input, ticket: ticket)
        } onCancel: {
            ticket.expire()
        }
        ticket.complete(envelope)
        guard envelope["ok"] as? Bool == true else {
            let error = envelope["error"] as? [String: Any] ?? [:]
            var details = error["details"] as? [String: Any] ?? error
            if let reason = error["reason"] { details["reason"] = reason }
            if let requestID = envelope["request_id"] { details["request_id"] = requestID }
            throw MinisDevFailure(code: error["code"] as? String ?? "native_error",
                                  message: error["message"] as? String ?? "原生引擎请求未成功。", details: details)
        }
        // A cancelled view stops observing; it never retries or silently cancels submitted work.
        try Task.checkCancellation()
        guard let value = envelope["data"] as? [String: Any] else {
            throw MinisDevFailure(code: "invalid_response", message: "原生引擎返回了错误的响应结构。")
        }
        return value
    }
}

extension MinisDevFailure: LocalizedError {
    var errorDescription: String? {
        let request = (details["request_id"] as? String).map { "\n请求 ID：" + $0 } ?? ""
        return "\(message) [\(code)]" + request
    }
}
