import Foundation

enum LLMError: LocalizedError {
    case invalidAPIKey(detail: String = "")
    case networkError(underlying: Error)
    case providerError(message: String)
    /// Transient server-side errors (HTTP 500/502/503/504/529) that should be
    /// retried on the same model rather than triggering a group fallback.
    ///
    /// [T-fallback-503-budget] `statusCode` is the HTTP status the mapping site
    /// actually saw, and is nil for transient conditions with no HTTP response
    /// of their own (stall/TTFB timeouts, empty responses, compaction breaches).
    /// It exists so the fallback planner can tell "the upstream answered 503,
    /// this model has no capacity" from "our link/stream misbehaved" WITHOUT
    /// substring-matching a body that may legitimately contain "503".
    case transientError(message: String, statusCode: Int? = nil)
    case decodingError(underlying: Error)
    case rateLimited
    case cancelled
    case unknown(underlying: Error?)

    var errorDescription: String? {
        switch self {
        case .invalidAPIKey(let detail):
            return detail.isEmpty ? "Invalid API key" : "Invalid API key: \(detail)"
        case .networkError(let error):
            return "Network error: \(error.localizedDescription)"
        case .providerError(let message):
            return "Provider error: \(message)"
        case .transientError(let message, _):
            return "Service temporarily unavailable: \(message)"
        case .decodingError(let error):
            return "Decoding error: \(error.localizedDescription)"
        case .rateLimited:
            return "Rate limited — please try again later"
        case .cancelled:
            return "Request was cancelled"
        case .unknown(let error):
            return "Unknown error: \(error?.localizedDescription ?? "no details")"
        }
    }

    var isNetworkError: Bool {
        if case .networkError = self { return true }
        return false
    }

    /// Explicit throttling only. Some Responses-API adapters preserve the
    /// machine code in a transient/provider message instead of `.rateLimited`.
    /// Do not infer throttling from prose such as "quota" or "429" (billing
    /// exhaustion and invalid requests must keep their existing error paths).
    var isRateLimitForChatRetry: Bool {
        switch self {
        case .rateLimited:
            return true
        case .transientError(let message, _), .providerError(let message):
            if message.range(of: #"\b(insufficient_quota|quota_exceeded|billing_hard_limit_reached)\b"#,
                             options: [.regularExpression, .caseInsensitive]) != nil { return false }
            return message.range(of: #"\b(rate_limit_exceeded|rate_limit_error)\b"#,
                                 options: [.regularExpression, .caseInsensitive]) != nil
        default:
            return false
        }
    }

    /// Errors that should be retried with countdown on the same provider.
    /// Includes both network errors and transient server-side errors (5xx).
    var isRetryable: Bool {
        switch self {
        case .networkError, .transientError:
            return true
        case .invalidAPIKey, .providerError, .decodingError, .rateLimited, .cancelled, .unknown:
            return false
        }
    }

    /// Errors that indicate the provider itself cannot serve this request
    /// (rate limit, invalid key, permanent provider-side rejection). Chat applies
    /// its explicit rate-limit budget before routing rate limits to the group;
    /// invalid keys and other permanent rejections still fall back immediately.
    ///
    /// Note: transientError and networkError are also fallbackable — after
    /// auto-retry is exhausted on the current model, group fallback kicks in.
    var fallbackReason: String {
        switch self {
        case .rateLimited: return "Rate limited"
        case .invalidAPIKey: return "Invalid API key"
        case .providerError(let msg): return "Provider error: \(String(msg.prefix(60)))"
        default: return "Error"
        }
    }

    var isFallbackable: Bool {
        switch self {
        case .rateLimited, .invalidAPIKey, .providerError:
            return true
        case .transientError, .networkError, .decodingError, .cancelled, .unknown:
            return false
        }
    }

    /// [T-fallback-503-budget] The HTTP status this error was mapped from, when
    /// the mapping site had one. nil for every non-HTTP condition.
    var httpStatusCode: Int? {
        if case .transientError(_, let code) = self { return code }
        return nil
    }

    /// A transient error the SERVER produced with a 5xx status — i.e. this
    /// model/deployment has no capacity right now, which another group member
    /// may well have. Distinct from a local/link transient (nil status), where
    /// switching models fixes nothing.
    var isServerCapacityTransient: Bool {
        guard let code = httpStatusCode else { return false }
        return (500...599).contains(code)
    }
}

// MARK: - Chat recovery: transport and provider evidence, never a tool result
// Deliberately separate from isRetryable/isFallbackable, which are also used
// by non-chat consumers (including compaction and image generation).
enum ChatFailure: Equatable {
    case unknown, network, server, throttled
    case model, credential, account, endpoint, unsupportedTools
    case context, payload, parameter, thinking, refusal, cancelled

    var grace: Int? {
        switch self {
        case .unknown: return 5
        case .network: return 10
        case .server: return 15
        case .throttled: return 20
        default: return nil
        }
    }

    var summary: String {
        switch self {
        case .network: return "网络连接中断"
        case .server: return "服务暂时不可用"
        case .throttled: return "服务暂时限流"
        case .credential: return "密钥或访问权限无效"
        case .account: return "余额不足或额度已耗尽"
        case .endpoint: return "接口地址或证书无效"
        case .model: return "当前模型不可用"
        case .unsupportedTools: return "当前模型不支持工具调用"
        case .context: return "上下文超出限制"
        case .payload: return "请求体过大"
        case .parameter, .thinking: return "请求参数不兼容"
        case .refusal: return "模型拒绝了本次请求"
        case .cancelled: return "已停止"
        case .unknown: return "请求异常，原因尚不明确"
        }
    }

    static func classify(_ error: Error, depth: Int = 0) -> Self {
        if error is CancellationError { return .cancelled }
        if error is ChatConnectionLost { return .network }
        guard depth < 5 else { return .unknown }
        if let llm = error as? LLMError {
            switch llm {
            case .cancelled: return .cancelled
            case .rateLimited: return .throttled
            case .invalidAPIKey(let detail):
                switch evidence(detail) {
                case .refusal: return .refusal
                case .model: return .model
                case .account: return .account
                default: return .credential
                }
            case .networkError(let underlying):
                let cause = classify(underlying, depth: depth + 1)
                return cause == .unknown ? .network : cause
            case .decodingError(let underlying): return classify(underlying, depth: depth + 1)
            case .unknown(let underlying):
                guard let underlying else { return .unknown }
                return classify(underlying, depth: depth + 1)
            case .providerError(let message): return evidence(message)
            case .transientError(let message, let status):
                return evidence(message, status: status)
            }
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorCancelled: return .cancelled
            case NSURLErrorBadURL, NSURLErrorUnsupportedURL, NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
                 NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected,
                 NSURLErrorClientCertificateRequired, NSURLErrorAppTransportSecurityRequiresSecureConnection:
                return .endpoint
            default: return .network
            }
        }
        if let inner = ns.userInfo[NSUnderlyingErrorKey] as? Error {
            let nested = classify(inner, depth: depth + 1)
            if nested != .unknown { return nested }
        }
        return evidence(ns.localizedDescription)
    }

    // Never infer a status from a free-floating number inside a message.
    static func evidence(_ message: String, status: Int? = nil) -> Self {
        let text = message.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        func has(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        var code = status
        if code == nil {
            for prefix in ["[", "http ", "gemini api error ", "antigravity api error "] where text.hasPrefix(prefix) {
                let suffix = text.dropFirst(prefix.count)
                guard suffix.count >= 3, let number = Int(suffix.prefix(3)) else { continue }
                let tail = suffix.dropFirst(3)
                if prefix == "[" && tail.first != "]" { continue }
                if tail.first?.isNumber == true { continue }
                code = number
                break
            }
        }
        if has("content_policy_violation", "content_filter", "safety_violation", "content policy violation",
               "model declined to respond", "content has been blocked", "内容审核未通过", "内容被拒绝") { return .refusal }
        if has("insufficient_quota", "billing_hard_limit_reached", "insufficient_balance", "credit balance is too low",
               "insufficient balance", "out of credits", "insufficient credits", "exceeded your current quota",
               "余额不足", "额度耗尽", "额度已耗尽", "额度不足", "账户欠费", "balance is insufficient", "insufficient funds", "配额已用完", "余额已用完") { return .account }
        if has("daily quota", "monthly quota", "daily limit", "monthly limit", "per day", "每日额度", "每月额度") &&
            has("exceed", "exhaust", "reached", "用尽", "已达", "用完") { return .account }
        if has("quota_exceeded") && !has("per_minute", "per minute", "per second", "retry after", "retrydelay") { return .account }
        if has("model_not_found", "model not found", "model is deprecated", "model is not available", "model_not_supported",
               "模型不存在", "模型已下架", "model_access_denied", "unsupported_model", "model_deprecated") || (has("model") && has("does not exist", "no access to", "do not have access")) { return .model }
        if has("invalid_api_key", "invalid api key", "incorrect api key", "authentication_error", "invalid_token", "密钥无效") { return .credential }
        if has("context_length_exceeded", "maximum context length", "context window exceeded", "prompt is too long", "上下文超出限制", "context length exceeded", "exceed context limit", "exceeds the context window") { return .context }
        if code == 413, has("too many tokens", "input is too long") { return .context }
        if code == 413 || has("request_too_large", "payload too large", "request entity too large", "maximum allowed number of bytes") { return .payload }
        if has("unsupported_tools", "tool_use_not_supported", "不支持工具") ||
            (has("tool", "function calling") && has("not support", "unsupported", "not allowed", "not available", "not enabled")) { return .unsupportedTools }
        if has("invalid base url", "no route for", "unknown path", "cannot post /", "接口地址错误", "invalid endpoint", "unknown endpoint", "invalid url", "certificate has expired", "certificate verify failed", "证书无效") { return .endpoint }
        if code == 401 { return .credential }
        // A bare 403 is not evidence that an entire account or key is invalid.
        if code == 403 { return .model }
        if code == 402 { return .account }
        if code == 404 || code == 410 { return .model }
        if code == 405 { return .endpoint }
        if code == 429 || has("rate_limit_exceeded", "rate_limit_error", "rate limit reached", "too many requests", "请求过于频繁") { return .throttled }
        if code == 408 || has("stream stalled mid-generation", "timed out", "request timeout", "connection reset by peer", "connection refused", "网络超时", "network connection was lost", "not connected to the internet", "连接已断开", "连接已中断", "网络连接中断") { return .network }
        if let code, (500...599).contains(code) { return .server }
        if has("server_error", "overloaded_error", "server overloaded", "service unavailable", "service temporarily unavailable", "服务器过载") { return .server }
        if has("thinking", "reasoning_effort") && has("unsupported", "not support", "unrecognized", "unknown parameter") { return .thinking }
        if has("invalid_request_error", "unsupported_parameter", "invalid parameter", "invalid_request", "invalid argument", "reason: max_output_tokens", "参数不合法") { return .parameter }
        if code == 400 || code == 422 { return .parameter }
        return .unknown
    }
}

extension LLMError {
    /// Called before adapters discard the body on 429 or turn every 403 into a
    /// credential error. Keep only the rejection category, not a second copy
    /// of arbitrary JSON or of the request echoed by a proxy.
    static func chatRejection(statusCode: Int, body: String) -> LLMError? {
        guard (400...499).contains(statusCode) else { return nil }
        let reason: String
        if let parsed = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] {
            let fields = parsed["error"] as? [String: Any] ?? parsed
            reason = ["code", "type", "status", "message", "detail", "error"].compactMap { fields[$0] as? String }.joined(separator: " ")
        } else { reason = body }
        let kind = ChatFailure.evidence(reason, status: statusCode)
        switch kind {
        case .account: return .providerError(message: "[\(statusCode)] insufficient_quota · \(kind.summary)")
        case .endpoint: return .providerError(message: "[\(statusCode)] invalid endpoint · \(kind.summary)")
        case .model where statusCode == 403 || statusCode == 429 || statusCode == 400: return .providerError(message: "[\(statusCode)] model_not_found · \(kind.summary)")
        case .refusal: return .providerError(message: "[\(statusCode)] content_policy_violation · \(String(reason.prefix(200)))")
        case .unsupportedTools: return .providerError(message: "[\(statusCode)] unsupported_tools · \(kind.summary)")
        case .credential where statusCode == 429: return .invalidAPIKey(detail: kind.summary)
        case .context where statusCode == 429 || statusCode == 413: return .providerError(message: "context_length_exceeded · \(kind.summary)")
        default: return nil
        }
    }
}
