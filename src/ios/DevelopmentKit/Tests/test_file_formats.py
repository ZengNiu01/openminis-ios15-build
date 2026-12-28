"""统一文件类型注册表与预览路由。"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[4]
IOS = ROOT / 'src/ios'
REGISTRY = (IOS / 'Agent/Chat/FileToolIO.swift').read_text(encoding='utf-8')
PICKER = (IOS / 'Views/Chat/AIChatView/AIChatView.swift').read_text(encoding='utf-8')
BAR = (IOS / 'Views/Chat/ChatInputBar.swift').read_text(encoding='utf-8')
BROWSER = (IOS / 'Views/Rootfs/FileBrowserView.swift').read_text(encoding='utf-8')
ATTACH = (IOS / 'Agent/Chat/AIChatViewModel+Attachments.swift').read_text(encoding='utf-8')


class FileTypeRegistryTests(unittest.TestCase):
    def test_registry_covers_all_categories(self):
        for ext in ['"jpg"', '"mp4"', '"mp3"', '"pdf"', '"docx"', '"xlsx"', '"pptx"',
                    '"md"', '"html"', '"txt"', '"json"', '"js"', '"swift"', '"epub"',
                    '"zip"', '"tar"']:
            self.assertIn(ext, REGISTRY, ext)
        for route in ['.image', '.media', '.quickLook', '.markdown', '.html', '.text', '.archive']:
            self.assertIn('preview: ' + route, REGISTRY, route)

    def test_registry_exposes_picker_icons_and_route(self):
        self.assertIn('static var pickerContentTypes: [UTType]', REGISTRY)
        self.assertIn('static func icon(forFileName name: String) -> String', REGISTRY)
        self.assertIn('static func previewRoute(for url: URL) -> FilePreviewRoute', REGISTRY)
        self.assertIn('static func isImage(_ ext: String) -> Bool', REGISTRY)
        self.assertIn('static func isVideo(_ ext: String) -> Bool', REGISTRY)
        self.assertIn('static var modelReadableExtensions: [String]', REGISTRY)

    def test_call_sites_use_the_registry(self):
        self.assertIn('contentTypes: FileTypeRegistry.pickerContentTypes,', PICKER)
        self.assertIn('FileTypeRegistry.icon(forFileName: attachment.cacheURL.lastPathComponent)', BAR)
        self.assertIn('FileTypeRegistry.icon(forFileName: fileName)', BAR)
        self.assertIn('switch FileTypeRegistry.previewRoute(for: url)', BROWSER)
        self.assertIn('FileTypeRegistry.isImage(ext)', ATTACH)
        self.assertIn('FileTypeRegistry.isVideo(ext)', ATTACH)

    def test_no_scattered_extension_lists_remain(self):
        # 旧的两处图标硬编码已移除，不再各自维护一份扩展名表。
        self.assertNotIn('if ["pdf", "doc", "docx", "pages"].contains(ext)', BAR)
        self.assertNotIn('if ["xls", "xlsx", "numbers"].contains(ext)', BAR)
        self.assertNotIn('case "md", "markdown", "mdown", "mkd":', BROWSER)


if __name__ == '__main__':
    unittest.main()
