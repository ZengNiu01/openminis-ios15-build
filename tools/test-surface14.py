from pathlib import Path
import unittest, re
from tree_sitter import Language, Parser
import tree_sitter_swift
R=Path(__file__).resolve().parents[1]
I=R/'src/ios'
class Surface14(unittest.TestCase):
 def test_swift_sources_parse(self):
  p=Parser(Language(tree_sitter_swift.language()))
  for n in ['DevelopmentKit/ChatSurfacePreferences.swift','DevelopmentKit/ChatRunStatusStrip.swift','Views/Settings/AppearanceSettingsView.swift','Views/Chat/AIChatView/Composer/ComposerSurface.swift','Views/Chat/AIChatView/AIChatView+InputBar.swift','Views/Chat/AIChatView/Toolbar/NavBarModifiers.swift','Views/Chat/AIChatView/AIChatView.swift','Agent/Chat/AIChatViewModel+Send.swift','Views/Chat/ChatInputBar.swift','Views/Chat/AIChatView/AIChatView+InputPopups.swift','DevelopmentKit/DevelopmentDistributionView.swift','DevelopmentKit/DevelopmentProjectsView.swift']:
   self.assertFalse(p.parse((I/n).read_bytes()).root_node.has_error,n)
 def test_three_preference_keys_are_shared(self):
  p=(I/'DevelopmentKit/ChatSurfacePreferences.swift').read_text()
  for key in ['chat.statusStrip.backgroundStyle','chat.composer.surfaceMode','chat.top.surfaceMode']:
   self.assertIn(key,p)
  self.assertIn('hasCustomWallpaper else { return 1 }',p)
  self.assertIn('background.original',p)
 def test_status_skin_changes_only_background(self):
  s=(I/'DevelopmentKit/ChatRunStatusStrip.swift').read_text()
  self.assertIn('if backgroundStyle == ChatSurfacePreferences.StatusStripStyle.leather.rawValue',s)
  self.assertIn('Image("LeatherRunStatus")',s)
  self.assertIn('ChatSurfacePreferences.wallpaperSurfaceOpacity',s)
  self.assertIn('.foregroundColor(.white)',s)
  self.assertIn('bolt.fill',s)
 def test_composer_background_opacity_does_not_fade_controls(self):
  s=(I/'Views/Chat/AIChatView/Composer/ComposerSurface.swift').read_text()
  self.assertIn('shape.fill(ChatColors.inputBg.opacity(wallpaperOpacity))',s)
  self.assertNotIn('content.opacity(wallpaperOpacity)',s)
  self.assertIn('followsWallpaper',s)
 def test_navigation_uses_surface_only_for_bar(self):
  s=(I/'Views/Chat/AIChatView/Toolbar/NavBarModifiers.swift').read_text()
  self.assertIn('toolbarBackground(navigationSurface, for: .navigationBar)',s)
  self.assertIn('MacOS27OpaqueNavigationBar(background: navigationSurface)',s)
  self.assertIn('.ignoresSafeArea(.container, edges: .top)',s)
 def test_user_commands_share_persisted_settings(self):
  p=(I/'DevelopmentKit/ChatSurfacePreferences.swift').read_text()
  send=(I/'Agent/Chat/AIChatViewModel+Send.swift').read_text()
  for phrase in ['ChatSurfacePreferences.parse(text)','ChatSurfacePreferences.apply(surface)','"nonmodal": true']:
   self.assertIn(phrase,send)
  for phrase in ['.statusStrip(.leather)','.statusStrip(.native)','.composer(.native)','.composer(.wallpaper)','.top(.native)','.top(.wallpaper)']:
   self.assertIn(phrase,p)
 def test_settings_have_all_three_options(self):
  s=(I/'Views/Settings/AppearanceSettingsView.swift').read_text()
  for key in ['statusStripStyle','composerSurfaceMode','topSurfaceMode']:
   self.assertIn(key,s)
  self.assertIn('状态条背景',s);self.assertIn('ChatSurfacePreferences.SurfaceMode',s)
 def test_diagnostic_message_chinese(self):
  s=(R/'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinProject/Project/ProjectCheck.swift').read_text()
  self.assertIn('安装需要 Irisin；构建不需要 Irisin。',s)
  self.assertNotIn('installing needs Irisin; building does not',s)
  d=(I/'DevelopmentKit/DevelopmentDistributionView.swift').read_text()
  self.assertIn('安装需要 Irisin；构建不需要 Irisin。',d)
 def test_icoud_retry_exposed_from_failed_chip(self):
  grid=(I/'Views/Chat/AIChatView/AIChatView+InputPopups.swift').read_text()
  chips=(I/'Views/Chat/ChatInputBar.swift').read_text()
  att=(I/'Agent/Chat/AIChatViewModel+Attachments.swift').read_text()
  self.assertIn('retryFailedFileAttachment(id: attachment.id)',grid)
  self.assertIn('onRetry()',chips);self.assertIn('下载失败 · 点击重试',chips)
  self.assertIn('func retryFailedFileAttachment(id: UUID)',att)
 def test_closed_user_command_examples(self):
  source=(I/'DevelopmentKit/ChatSurfacePreferences.swift').read_text()
  rules=re.findall(r'#"(.*?)"#,\s*(\.\w+\(\.\w+\))',source)
  def actual(text):
   value=text.strip().lower().replace(' ','').replace('　','')
   for body,result in rules:
    if re.fullmatch(r'(?:请)?(?:把|将)?'+body+r'[。！!]?', value): return result
   return None
  positives={
   '把状态条换成皮革背景':'.statusStrip(.leather)',
   '切换状态条为原生背景':'.statusStrip(.native)',
   '输入框恢复原生':'.composer(.native)',
   '输入框跟随壁纸透明':'.composer(.wallpaper)',
   '顶部区域也跟随壁纸显示透明度':'.top(.wallpaper)',
   '恢复顶部栏原生背景':'.top(.native)',
  }
  for text, expected in positives.items(): self.assertEqual(actual(text),expected,text)
  for text in ['不要状态条切换原生','“状态条换成皮革背景”','解释一下顶部跟随壁纸','输入框跟随壁纸透明并删除文件']:
   self.assertIsNone(actual(text),text)
 def test_no_global_or_fake_image_alpha(self):
  p=(I/'DevelopmentKit/ChatSurfacePreferences.swift').read_text()
  self.assertIn('chat.background.opacity',p)
  strip=(I/'DevelopmentKit/ChatRunStatusStrip.swift').read_text()
  self.assertIn('.foregroundColor(.white)',strip)
  self.assertIn('Capsule().fill(ChatColors.background.opacity(ChatSurfacePreferences.wallpaperSurfaceOpacity))',strip)
if __name__=='__main__': unittest.main(verbosity=2)
