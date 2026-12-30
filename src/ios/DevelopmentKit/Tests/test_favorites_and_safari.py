"""消息级收藏（A）与 Safari 兜底（仅浏览器不可用的设备生效）。"""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[4]
IOS = ROOT / 'src/ios'
SCHEMA = (IOS / 'Agent/Chat/ChatStore+Schema.swift').read_text(encoding='utf-8')
QUERIES = (IOS / 'Agent/Chat/ChatStore+SessionQueries.swift').read_text(encoding='utf-8')
VM = (IOS / 'Agent/Chat/AIChatViewModel.swift').read_text(encoding='utf-8')
EDIT = (IOS / 'Agent/Chat/AIChatViewModel+EditMessage.swift').read_text(encoding='utf-8')
FOOTER = (IOS / 'Agent/MessageList/CollectionViewMessageListV3/Cells/BridgedAssistantFooterV3.swift').read_text(encoding='utf-8')
WEBVIEW = (IOS / 'Agent/BrowserUse/BrowserWebView.swift').read_text(encoding='utf-8')
SHEET = (IOS / 'Agent/BrowserUse/BrowserSheetView.swift').read_text(encoding='utf-8')


class MessageFavoriteTests(unittest.TestCase):
    def test_favorites_table_exists(self):
        self.assertIn('CREATE TABLE IF NOT EXISTS message_favorites', SCHEMA)
        for col in ['message_id', 'session_id', 'role', 'snippet', 'created_at']:
            self.assertIn(col, SCHEMA)

    def test_store_can_set_list_and_delete(self):
        self.assertIn('func setMessageFavorite(', QUERIES)
        self.assertIn('func favoriteMessageIds() -> Set<String>', QUERIES)
        self.assertIn('func favoriteMessages()', QUERIES)
        self.assertIn('DELETE FROM message_favorites WHERE message_id = ?', QUERIES)

    def test_view_model_toggles_and_persists(self):
        self.assertIn('@Published var favoriteMessageIds: Set<String> = []', VM)
        self.assertIn('func toggleFavorite(_ message: ChatMessage)', EDIT)
        self.assertIn('await ChatStore.shared.setMessageFavorite(', EDIT)
        self.assertIn('func loadFavoriteMessageIds()', EDIT)

    def test_user_row_has_star_and_message_state(self):
        self.assertIn('@Published var isFavorite: Bool = false', (IOS / 'Agent/Chat/ChatModels.swift').read_text(encoding='utf-8'))
        self.assertIn('message.isFavorite = next', EDIT)
        self.assertIn('showsFavorite: true', (IOS / 'Views/Chat/ChatMessageViews.swift').read_text(encoding='utf-8'))
        self.assertIn('.chatFavoriteMessageRequested', (IOS / 'Views/Chat/AssistantBlockView.swift').read_text(encoding='utf-8'))

    def test_favorites_panel_and_composer_buttons(self):
        comp = (IOS / 'Views/Chat/AIChatView/AIChatView+ComposerControls.swift').read_text(encoding='utf-8')
        chat = (IOS / 'Views/Chat/AIChatView/AIChatView.swift').read_text(encoding='utf-8')
        self.assertIn('private var favoritesButton: some View', comp)
        self.assertIn('private var photosButton: some View', comp)
        self.assertIn('Button { showFavorites = true }', comp)
        self.assertIn('Button { showPhotoPicker = true }', comp)
        self.assertIn('favoritesButton\n            photosButton', comp)
        self.assertIn('@State var showFavorites = false', chat)
        self.assertIn('.sheet(isPresented: $showFavorites) { FavoritesListView() }', chat)
        views = (IOS / 'Views/Chat/ChatMessageViews.swift').read_text(encoding='utf-8')
        self.assertIn('struct FavoritesListView: View', views)
        self.assertIn('ChatStore.shared.favoriteMessages()', views)
        self.assertIn('.scrollToMessageRequested', views)

    def test_footer_has_star_button(self):
        self.assertIn('showsFavorite: true', FOOTER)
        self.assertIn('isFavorited: message.isFavorite', FOOTER)
        self.assertIn('onFavorite: { vm.toggleFavorite(message) }', FOOTER)


class SafariFallbackTests(unittest.TestCase):
    def test_fallback_only_when_probe_fails(self):
        self.assertIn('final class BrowserSafariFallback', WEBVIEW)
        self.assertIn('func probeIfNeeded()', WEBVIEW)
        self.assertIn('self.probe === view', WEBVIEW)
        self.assertIn('UIApplication.shared.applicationState == .active', WEBVIEW)
        self.assertIn('case .terminated: self.activate()', WEBVIEW)
        self.assertNotIn('UserDefaults.standard.bool(forKey:', WEBVIEW)
        self.assertIn('listener?.finish(.uncertain', WEBVIEW)
        self.assertIn('evaluateJavaScript("6*7")', WEBVIEW)

    def test_safari_requires_web_url(self):
        body = WEBVIEW[WEBVIEW.index('struct SafariBrowserView'):]
        self.assertLess(body.index('["http", "https"].contains(scheme)'), body.index('SFSafariViewController(url: url)'))
        self.assertLess(body.index('url.host?.isEmpty == false'), body.index('SFSafariViewController(url: url)'))
        self.assertIn('if !safariFallback.isActive { manager?.loadURL(trimmed); return }', SHEET)

    def test_single_probe_and_failure_budget(self):
        self.assertEqual(WEBVIEW.count("class SafariProbeDelegate:"), 1)
        self.assertEqual(WEBVIEW.count("func noteRealNavigationSucceeded()"), 1)
        code = (IOS / "Agent/BrowserUse/BrowserUseManager.swift").read_text()
        self.assertIn("timedOut && !sawCommit", code)
        self.assertNotIn("WebContentXPCDomainProbe.latestVerdict == .serviceAbsent", code)
        self.assertIn("attempt <= Self.maxAutoRecoveries", code)

    def test_no_stale_finish(self):
        code = (IOS / 'Agent/BrowserUse/BrowserUseManager.swift').read_text()
        finish = code[code.index('didFinish navigation:'):]
        self.assertLess(finish.index('guard webView === self.webView'), finish.index('noteRealNavigationSucceeded()'))
        self.assertIn('safariFallback.backgrounded()', SHEET)

    def test_sheet_uses_safari_only_when_active(self):
        self.assertIn('if safariFallback.isActive {', SHEET)
        self.assertIn('SafariBrowserView(request: request)', SHEET)
        self.assertIn('BrowserWebView(manager: manager)', SHEET)
        self.assertIn('safariFallback.probeIfNeeded()', SHEET)

    def test_safari_is_not_a_resizable_child(self):
        body = WEBVIEW.split('struct SafariBrowserView:', 1)[1].split('// MARK:', 1)[0]
        self.assertNotIn('addChild(', body)
        self.assertNotIn('addSubview(', body)
        self.assertIn('.fullScreenCover(item: $safariRequest)', SHEET)
        self.assertIn('safariViewControllerDidFinish', body)
        self.assertIn('return controller', body)
        self.assertEqual(body.count('SFSafariViewController(url:'), 1)

    def test_only_explicit_submission_presents_safari(self):
        self.assertEqual(SHEET.count('safariRequest = request'), 1)
        submit = SHEET.split('private func submitAddress', 1)[1].split('private var fallbackPanel', 1)[0]
        self.assertIn('safariRequest == nil', submit)
        self.assertIn('safariRequest = request', submit)
        self.assertIn('submitAddress(text)', SHEET)
        self.assertNotIn('safariURL =', SHEET)
        self.assertIn('if !isFullscreen && !safariFallback.isActive', SHEET)

    def test_safari_is_not_a_wk_blank_probe(self):
        self.assertIn('if !safariFallback.isActive, safariRequest == nil, let manager = pool.activeManager', SHEET)
        self.assertIn('guard id == latestSheet', WEBVIEW)

    def test_probe_records_stages_and_one_terminal_result(self):
        probe = WEBVIEW.split('class SafariProbeDelegate:', 1)[1].split('struct SafariBrowserView:', 1)[0]
        self.assertIn('ProcessInfo.processInfo.systemUptime', probe)
        self.assertIn('didStartProvisionalNavigation', probe)
        self.assertIn('didCommit navigation:', probe)
        self.assertIn('mark("HTML 完成，开始脚本")', probe)
        self.assertIn('guard !finished else { return }', probe)
        self.assertLess(probe.index('finished = true'), probe.index('done(value)'))
        self.assertLess(WEBVIEW.index('lastProbe = delegate.summary'), WEBVIEW.index('delegate = nil'))

    def test_normal_device_keeps_wkwebview(self):
        # 未激活时仍走原来的 BrowserWebView + 错误浮层，行为不变。
        body = SHEET[SHEET.index('if safariFallback.isActive {'):]
        body = body[:body.index('} else {')]
        self.assertNotIn('BrowserWebView', body)
        self.assertIn('BrowserLoadErrorOverlay(manager: manager)', SHEET)


if __name__ == '__main__':
    unittest.main()
