"""客户端标识开关：per-session、默认关闭，开启后覆盖请求头。"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[4]
ID = (ROOT / 'src/ios/Providers/ProviderClientIdentity.swift').read_text(encoding='utf-8')
FACTORY = (ROOT / 'src/ios/Providers/LLMProviderFactory.swift').read_text(encoding='utf-8')
VM = (ROOT / 'src/ios/Agent/Chat/AIChatViewModel+ProviderFactory.swift').read_text(encoding='utf-8')
SHEET = (ROOT / 'src/ios/Agent/Chat/AIChatViewModel+ToolCountCompaction.swift').read_text(encoding='utf-8')
YAML = (ROOT / 'codemagic.yaml').read_text(encoding='utf-8')


class ClientIdentityTests(unittest.TestCase):
    def test_three_identities_and_their_headers(self):
        for case in ('case codexCLI', 'case codexDesktop', 'case claudeCode'):
            self.assertIn(case, ID)
        self.assertIn('codex-tui/\(codexTuiVersion) (Mac OS 26.3.1; arm64) Apple_Terminal/466 (codex-tui; \(codexTuiVersion))', ID)
        self.assertIn('static let codexTuiVersion = "0.118.0"', ID)
        self.assertIn('"originator": "codex-tui"', ID)
        self.assertIn('"originator": "codex_chatgpt_desktop"', ID)
        self.assertNotIn('"Originator": "codex_cli_rs"', ID)
        self.assertNotIn('Openai-Beta', ID)
        self.assertIn('"User-Agent": "Codex Desktop/', ID)
        self.assertIn('"User-Agent": "claude-cli/\\(Self.claudeVersion) (external, cli)"', ID)
        self.assertIn('"X-App": "cli"', ID)

    def test_version_follows_the_official_codex_constant(self):
        # 写死旧版本号会得到 403 client_not_allowed（「请升级客户端至最新版本」）
        self.assertIn('static let codexVersion = OpenAIProvider.codexClientVersion', ID)
        self.assertNotIn('static let codexVersion = "0.48.0"', ID)

    def test_responses_protocol_switch(self):
        self.assertIn('static func responsesProtocol(scope: String) -> Bool', ID)
        self.assertIn('static func setResponsesProtocol(_ value: Bool, scope: String)', ID)
        self.assertIn('provider.forceResponsesAPI = true', ID)
        self.assertIn('Text("使用 Responses 协议")', SHEET)
        self.assertIn('ProviderClientIdentity.setResponsesProtocol(value, scope: vm.automationScope)', SHEET)

    def test_scope_is_per_session_and_default_off(self):
        self.assertIn('"provider.clientIdentity.\\(scope)"', ID)
        self.assertIn('guard let raw = UserDefaults.standard.string(forKey: key(scope: scope)) else { return nil }', ID)
        self.assertIn('defaults.removeObject(forKey: key(scope: scope))', ID)

    def test_identity_is_applied_last_on_every_openai_branch(self):
        self.assertIn('ProviderClientIdentity.activeScope = automationScope', VM)
        self.assertIn('ProviderClientIdentity.apply(to: p)', VM)
        wrap = VM[VM.index('func wrap(_ p: OpenAIProvider)'):]
        wrap = wrap[:wrap.index('switch instance.providerType')]
        self.assertLess(wrap.index('applyModelOverrides'), wrap.index('ProviderClientIdentity.apply(to: p)'))

    def test_anthropic_path_uses_claude_code_user_agent(self):
        self.assertIn('ProviderClientIdentity.stored(scope: ProviderClientIdentity.activeScope) == .claudeCode', FACTORY)
        self.assertIn('ua = ProviderClientIdentity.claudeCode.headers["User-Agent"]', FACTORY)

    def test_session_and_request_ids_match_official_clients(self):
        self.assertIn('static func stableSessionId(scope: String) -> String', ID)
        self.assertIn('static func freshRequestId() -> String', ID)
        self.assertIn('provider.extraHeaders["session-id"] = sessionId', ID)
        self.assertIn('provider.extraHeaders["thread-id"] = sessionId', ID)
        self.assertIn('provider.extraHeaders["x-client-request-id"] = sessionId', ID)
        self.assertNotIn('provider.extraHeaders["session_id"]', ID)
        self.assertIn('"x-codex-exclude": "tools,usage.attribution"', ID)
        self.assertIn('provider.extraHeaders["Accept"] = "text/event-stream"', ID)
        # 每请求钩子必须链式，不能覆盖 OpenCode 的会话头
        self.assertNotIn('perRequestHeaders = { body in', ID)

    def test_settings_switch_is_default_off_and_per_session(self):
        self.assertIn('@State private var clientIdentityOn = false', SHEET)
        self.assertIn('Toggle(isOn: $clientIdentityOn)', SHEET)
        self.assertIn('Text("伪装为官方客户端")', SHEET)
        self.assertIn('ProviderClientIdentity.set(value ? clientIdentityChoice : nil, scope: vm.automationScope)', SHEET)
        self.assertIn('ProviderClientIdentity.stored(scope: vm.automationScope)', SHEET)
        self.assertIn('Picker("客户端", selection: $clientIdentityChoice)', SHEET)

    def test_version_bumped(self):
        self.assertRegex(YAML, r'CLOUD_PACKAGE_VERSION: "1\.15\.\d+"')


if __name__ == '__main__':
    unittest.main()
