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

    /// Versions the UA advertises. Kept next to the headers so a bump is one edit.
    static let codexVersion = "0.48.0"
    static let claudeVersion = "2.1.280"

    var headers: [String: String] {
        switch self {
        case .codexCLI:
            // codex-rs sends originator + OpenAI-Beta and a plain (Rust) UA.
            return [
                "User-Agent": "codex_cli_rs/\(Self.codexVersion) (Mac OS 15.2.0; arm64)",
                "Originator": "codex_cli_rs",
                "Openai-Beta": "responses=experimental",
                "Version": Self.codexVersion,
                "X-Client-Name": "codex_cli_rs",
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

    /// Overwrite the identity headers on an OpenAI-family provider.
    ///
    /// Applied last (after the user's own custom UA and the model overrides),
    /// because the whole point is to win over what the app would otherwise say
    /// about itself. OAuth Codex instances are included on purpose: a user who
    /// turns this on for a relay wants the relay to see the official client.
    static func apply(to provider: OpenAIProvider, scope: String? = nil) {
        guard let identity = stored(scope: scope ?? activeScope) else { return }
        for (field, value) in identity.headers {
            provider.extraHeaders[field] = value
        }
    }
}
