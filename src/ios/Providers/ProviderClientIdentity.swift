//
//  ProviderClientIdentity.swift
//  Minis — provider request identity
//
//  [T-client-identity] Some third-party relays inspect the client identity of
//  the request (User-Agent / originator / stainless headers) and refuse or
//  flag traffic that is not one of the official clients. This lets a
//  conversation opt in to present itself as one of those clients, so the
//  relay's own compatibility path is used instead of its "unexpected client"
//  path.
//
//  Scope: PER SESSION (`provider.clientIdentity.<scope>`), default off. The
//  switch lives in the per-session automation sheet, next to seamless
//  compaction, because that sheet already owns the "this conversation only"
//  settings.
//
//  Only the identity headers are rewritten — URL, auth, body and streaming
//  are untouched, so the request is still a normal Minis request apart from
//  what it says about itself.
//

import Foundation

enum ProviderClientIdentity: String, CaseIterable, Identifiable {
    case codexCLI = "codex_cli"
    case codexDesktop = "codex_desktop"
    case claudeCode = "claude_code"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .codexCLI: return "Codex CLI"
        case .codexDesktop: return "Codex Desktop"
        case .claudeCode: return "Claude Code"
        }
    }

    /// [T-client-identity-version] 必须跟官方 OAuth 路径同一个常量：服务端
    /// 按客户端版本号判「最新官方客户端」，旧号直接回 403 client_not_allowed
    /// （「请升级客户端至最新版本」）。写死一个旧版本号就是这次的原因。
    static let codexVersion = OpenAIProvider.codexClientVersion
    /// [T-client-identity-tui] 官方 Codex CLI（TUI）抓到的 UA 样本：
    /// `codex-tui/0.118.0 (Mac OS 26.3.1; arm64) Apple_Terminal/466 (codex-tui; 0.118.0)`
    /// —— 前缀是 `codex-tui`，不是 `codex_cli_rs`，格式也不同。
    static let codexTuiVersion = "0.118.0"
    static let codexTuiUserAgent =
        "codex-tui/\(codexTuiVersion) (Mac OS 26.3.1; arm64) Apple_Terminal/466 (codex-tui; \(codexTuiVersion))"
    static let claudeVersion = "2.1.280"

    var headers: [String: String] {
        switch self {
        case .codexCLI:
            // codex-rs sends originator + OpenAI-Beta and a plain (Rust) UA.
            return [
                "User-Agent": Self.codexTuiUserAgent,
                "Originator": "codex_cli_rs",
                "Openai-Beta": "responses=experimental",
                "Version": Self.codexTuiVersion,
                "X-Client-Name": "codex-tui",
            ]
        case .codexDesktop:
            return [
                "User-Agent": "Codex Desktop/1.0.0 (Mac OS 15.2.0; arm64)",
                "Originator": "codex_desktop",
                "Openai-Beta": "responses=experimental",
                "Version": "1.0.0",
                "X-Client-Name": "codex_desktop",
            ]
        case .claudeCode:
            // The exact set the Anthropic CLI sends on message requests; the
            // OAuth token request uses the same constant for the same reason.
            return [
                "User-Agent": "claude-cli/\(Self.claudeVersion) (external, cli)",
                "X-Stainless-Lang": "js",
                "X-Stainless-Package-Version": "0.106.0",
                "X-Stainless-OS": "Linux",
                "X-Stainless-Arch": "arm64",
                "X-Stainless-Runtime": "node",
                "X-Stainless-Runtime-Version": "v24.18.0",
                "X-Stainless-Retry-Count": "0",
                "X-Stainless-Timeout": "600",
                "X-App": "cli",
                "Anthropic-Dangerous-Direct-Browser-Access": "true",
            ]
        }
    }

    // MARK: - Per-session storage

    static func key(scope: String) -> String { "provider.clientIdentity.\(scope)" }

    /// nil means "off" (the default for every conversation).
    static func stored(scope: String) -> ProviderClientIdentity? {
        guard let raw = UserDefaults.standard.string(forKey: key(scope: scope)) else { return nil }
        return ProviderClientIdentity(rawValue: raw)
    }

    static func set(_ value: ProviderClientIdentity?, scope: String) {
        let defaults = UserDefaults.standard
        if let value {
            defaults.set(value.rawValue, forKey: key(scope: scope))
        } else {
            defaults.removeObject(forKey: key(scope: scope))
        }
    }

    // MARK: - 协议形态

    /// [T-client-identity-responses] 用 Responses 协议（官方 CLI 的形态）。
    static func responsesKey(scope: String) -> String {
        "provider.clientIdentity.responses.\(scope)"
    }

    static func responsesProtocol(scope: String) -> Bool {
        UserDefaults.standard.bool(forKey: responsesKey(scope: scope))
    }

    static func setResponsesProtocol(_ value: Bool, scope: String) {
        UserDefaults.standard.set(value, forKey: responsesKey(scope: scope))
    }

    // MARK: - Applying

    /// The conversation whose provider is being built. Set by the view model
    /// before it builds an agent provider; providers are rebuilt per session,
    /// so this is read at build time, not per request.
    private static let scopeLock = NSLock()
    private static var scopeStorage = "unsaved"

    static var activeScope: String {
        get {
            scopeLock.lock()
            defer { scopeLock.unlock() }
            return scopeStorage
        }
        set {
            scopeLock.lock()
            scopeStorage = newValue
            scopeLock.unlock()
        }
    }

    /// [T-client-identity-session] 官方客户端每个会话发一个稳定的 session_id /
    /// conversation_id，每请求再带一个 x-client-request-id。这里按会话存一个
    /// UUID，同一会话内所有请求复用同一个值 —— 随机值会让服务端的会话缓存
    /// 全部失效，比不带更糟。
    static func stableSessionId(scope: String) -> String {
        let key = "provider.clientIdentity.sessionId.\(scope)"
        if let existing = UserDefaults.standard.string(forKey: key) { return existing }
        let fresh = UUID().uuidString.lowercased()
        UserDefaults.standard.set(fresh, forKey: key)
        return fresh
    }

    /// 每次请求都换一个的 request id（官方客户端就是这样发的）。
    static func freshRequestId() -> String { UUID().uuidString.lowercased() }

    /// Overwrite the identity headers on an OpenAI-family provider.
    ///
    /// Applied last (after the user's own custom UA and the model overrides),
    /// because the whole point is to win over what the app would otherwise say
    /// about itself. OAuth Codex instances are included on purpose: a user who
    /// turns this on for a relay wants the relay to see the official client.
    static func apply(to provider: OpenAIProvider, scope: String? = nil) {
        let resolved = scope ?? activeScope
        guard let identity = stored(scope: resolved) else { return }
        for (field, value) in identity.headers {
            provider.extraHeaders[field] = value
        }
        // [T-client-identity-session] 会话级稳定 id + 请求级 id。
        let sessionId = stableSessionId(scope: resolved)
        provider.extraHeaders["session_id"] = sessionId
        provider.extraHeaders["conversation_id"] = sessionId
        provider.extraHeaders["Accept"] = "text/event-stream"
        // 每请求换一个 request id：链式包住已有的 per-request 钩子（OpenCode
        // 会话头就是靠它），不要覆盖。
        // [T-client-identity-responses] 官方 Codex CLI 走 /responses，不是
        // /chat/completions。API key 模式下本 app 默认走 chat，服务端按协议
        // 形态一眼就能看出不是官方客户端 —— 打开这个选项才切到 responses。
        if (identity == .codexCLI || identity == .codexDesktop),
           responsesProtocol(scope: resolved) {
            provider.forceResponsesAPI = true
        }
        let previous = provider.perRequestHeaders
        provider.perRequestHeaders = { body in
            var headers = previous?(body) ?? [:]
            headers["x-client-request-id"] = ProviderClientIdentity.freshRequestId()
            return headers
        }
    }
}
