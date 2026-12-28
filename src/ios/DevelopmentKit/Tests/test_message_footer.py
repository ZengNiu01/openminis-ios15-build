"""消息底部操作栏：时间格式与引用/追加标记。"""
from pathlib import Path
import re
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[4]
IOS = ROOT / 'src/ios'
MODELS = (IOS / 'Agent/Chat/ChatModels.swift').read_text(encoding='utf-8')
FOOTER = (IOS / 'Views/Chat/ChatMessageViews.swift').read_text(encoding='utf-8')
BRIDGED = (IOS / 'Agent/MessageList/CollectionViewMessageListV3/Cells/BridgedAssistantFooterV3.swift').read_text(encoding='utf-8')
SEND = (IOS / 'Agent/Chat/AIChatViewModel+Send.swift').read_text(encoding='utf-8')
EDIT = (IOS / 'Agent/Chat/AIChatViewModel+EditMessage.swift').read_text(encoding='utf-8')
INPUT_BAR = (IOS / 'Views/Chat/AIChatView/AIChatView+InputBar.swift').read_text(encoding='utf-8')
CHIP = (IOS / 'Views/Chat/ChatInputBar.swift').read_text(encoding='utf-8')
BLOCK_VIEW = (IOS / 'Views/Chat/AssistantBlockView.swift').read_text(encoding='utf-8')
CONVERSION = (IOS / 'Agent/Chat/RawMessage+Conversion.swift').read_text(encoding='utf-8')
SWIFT = '/tmp/swift173/swift'


def marker_block():
    start = MODELS.index('// MARK: - [T-message-footer]')
    return MODELS[start:]


class MessageFooterTests(unittest.TestCase):
    def test_timestamp_format(self):
        body = 'import Foundation\n' + marker_block() + '''
let f = DateFormatter()
f.locale = Locale(identifier: "en_US_POSIX")
f.dateFormat = "yyyy-MM-dd HH:mm:ss"
let d = f.date(from: "2026-12-28 22:30:40")!
print(MessageTimestamp.string(for: d, locale: Locale(identifier: "zh_CN")))
precondition(MessageTimestamp.period(for: 0) == "凌晨")
precondition(MessageTimestamp.period(for: 4) == "凌晨")
precondition(MessageTimestamp.period(for: 5) == "早上")
precondition(MessageTimestamp.period(for: 8) == "上午")
precondition(MessageTimestamp.period(for: 12) == "中午")
precondition(MessageTimestamp.period(for: 13) == "下午")
precondition(MessageTimestamp.period(for: 22) == "晚上")
precondition(MessageTimestamp.modelString(for: d) == "2026-12-28 22:30:40")
'''
        with __import__('tempfile').TemporaryDirectory() as tmp:
            path = Path(tmp) / 'ts.swift'
            path.write_text(body)
            out = subprocess.run([SWIFT, '-interpret', str(path)], capture_output=True, text=True, timeout=120)
            self.assertEqual(out.returncode, 0, out.stderr[-400:])
            self.assertRegex(out.stdout.strip(),
                             r'^2026年12月28日星期一晚上22点30分40秒$')

    def test_compose_parse_roundtrip(self):
        body = 'import Foundation\n' + marker_block() + '''
let q = MessageQuote(messageId: "abc", roleLabel: "助手",
                     date: Date(timeIntervalSince1970: 0), snippet: "第一行\\n第二行")
let out = UserMessageMarkers.compose(quote: q, append: true, body: "请解释这里")
precondition(out.contains("<user-quote id=\\"abc\\" role=\\"助手\\""))
precondition(out.contains("> 第一行\\n> 第二行"))
precondition(out.contains("</user-quote>"))
precondition(out.contains(UserMessageMarkers.appendHeader))
let parsed = UserMessageMarkers.parse(out)
precondition(parsed.quote?.messageId == "abc")
precondition(parsed.quote?.roleLabel == "助手")
precondition(parsed.quote?.snippet == "第一行\\n第二行")
precondition(parsed.isAppend)
precondition(parsed.body == "请解释这里")
let plain = UserMessageMarkers.parse("普通消息")
precondition(plain.quote == nil && !plain.isAppend && plain.body == "普通消息")
precondition(UserMessageMarkers.body(out) == "请解释这里")
print("ok")
'''
        with __import__('tempfile').TemporaryDirectory() as tmp:
            path = Path(tmp) / 'markers.swift'
            path.write_text(body)
            out = subprocess.run([SWIFT, '-interpret', str(path)], capture_output=True, text=True, timeout=120)
            self.assertEqual(out.returncode, 0, out.stderr[-400:])
            self.assertIn('ok', out.stdout)

    def test_user_footer_has_time_and_buttons(self):
        self.assertIn('MessageActionBar(', FOOTER)
        self.assertIn('showsEdit: onEdit != nil', FOOTER)
        self.assertIn('showsAppend: true', FOOTER)
        self.assertIn('onCopy: { UIPasteboard.general.string = userDisplayText }', FOOTER)
        self.assertIn('.chatAppendMessageRequested', FOOTER)

    def test_assistant_footer_has_time_speak_copy_quote(self):
        self.assertIn('showsSpeak: plainTextForFooterAction != nil && !vm.isProcessing', BRIDGED)
        self.assertIn('showsCopy: plainTextForFooterAction != nil', BRIDGED)
        self.assertIn('showsQuote: plainTextForFooterAction != nil', BRIDGED)
        self.assertIn('onQuote: { vm.beginQuote(message) }', BRIDGED)
        self.assertIn('let showsActionBar = message.role == .assistant', BRIDGED)

    def test_quote_and_append_flow(self):
        self.assertIn('vm.beginQuote(msg)', BLOCK_VIEW)
        self.assertIn('vm.beginAppend(msg)', BLOCK_VIEW)
        self.assertIn('pendingQuoteForSend', SEND)
        self.assertIn('UserMessageMarkers.compose(quote: pendingQuoteForSend', SEND)
        self.assertIn('clearPendingMessageRefs()', SEND)
        self.assertIn('func beginQuote(_ message: ChatMessage)', EDIT)
        self.assertIn('func beginAppend(_ message: ChatMessage)', EDIT)
        self.assertIn('UserMessageMarkers.body(content)', CONVERSION)

    def test_input_bar_shows_quote_and_append_chips(self):
        self.assertIn('if let quote = vm.pendingQuote {', INPUT_BAR)
        self.assertIn('if let target = vm.pendingAppendTarget {', INPUT_BAR)
        self.assertIn('PendingMessageRefChip(title: "引用 · \\(quote.roleLabel)"', INPUT_BAR)
        self.assertIn('struct PendingMessageRefChip', CHIP)


if __name__ == '__main__':
    unittest.main()


class MessageFooterFollowUpTests(unittest.TestCase):
    COMPOSER = (IOS / 'Views/Chat/AIChatView/AIChatView+ComposerControls.swift').read_text(encoding='utf-8')
    SEND_BTN = (IOS / 'Views/Chat/AIChatView/Composer/ChatSendButton.swift').read_text(encoding='utf-8')
    VM = (IOS / 'Agent/Chat/AIChatViewModel.swift').read_text(encoding='utf-8')
    SCROLL = (IOS / 'Agent/MessageList/CollectionViewMessageListV3/Coordinator/MessageListV3Coordinator+Scroll.swift').read_text(encoding='utf-8')
    BIND = (IOS / 'Agent/MessageList/CollectionViewMessageListV3/Coordinator/MessageListV3Coordinator+Bindings.swift').read_text(encoding='utf-8')
    PROMPT = (IOS / 'Agent/Chat/AIChatViewModel+SystemPrompt.swift').read_text(encoding='utf-8')

    def test_composer_placeholder_switches_by_mode(self):
        self.assertIn('private var composerPlaceholder: String {', self.COMPOSER)
        self.assertIn('if vm.pendingAppendTarget != nil {', self.COMPOSER)
        self.assertIn('AppLocalized("Append to the previous instruction…")', self.COMPOSER)
        self.assertIn('AppLocalized("Ask about the quoted message…")', self.COMPOSER)
        self.assertIn('placeholder: composerPlaceholder,', self.COMPOSER)
        self.assertIn('placeholderRotation: composerPlaceholderRotation,', self.COMPOSER)
        self.assertIn('if vm.pendingAppendTarget != nil || vm.pendingQuote != nil { return [] }', self.COMPOSER)

    def test_send_button_says_append_in_append_mode(self):
        self.assertIn('vm.pendingAppendTarget != nil', self.SEND_BTN)
        self.assertIn('Text("Append and send"', self.SEND_BTN)

    def test_quote_card_jumps_to_original(self):
        self.assertIn('let scrollToMessage = PassthroughSubject<UUID, Never>()', self.VM)
        self.assertIn('func scrollToMessage(id: UUID)', self.SCROLL)
        self.assertIn('vm.scrollToMessage', self.BIND)
        self.assertIn('.scrollToMessageRequested', BLOCK_VIEW)
        self.assertIn('Button(action: jumpToOriginal)', FOOTER)
        self.assertIn('userInfo: ["messageId": quote.messageId]', FOOTER)

    def test_assistant_footer_has_retry_and_share(self):
        self.assertIn('showsRetry: bridge.onRetry != nil && !vm.isProcessing', BRIDGED)
        self.assertIn('showsShare: bridge.onShareMessages != nil', BRIDGED)
        self.assertIn('onRetry: { bridge.onRetry?() }', BRIDGED)
        self.assertIn('onShare: { bridge.onShareMessages?() }', BRIDGED)
        self.assertIn('iconButton("arrow.clockwise", "重新生成", onRetry)', FOOTER)
        self.assertIn('iconButton("square.and.arrow.up", "分享", onShare)', FOOTER)

    def test_system_prompt_prefers_direct_delivery(self):
        self.assertIn('File delivery:', self.PROMPT)
        self.assertIn('do NOT copy it into workspace/attachments first', self.PROMPT)
        self.assertIn('Prefer the built-in previewer', self.PROMPT)
