"""附件支持的文件类型扩展。"""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[4]
IOS = ROOT / 'src/ios'
PICKER = (IOS / 'Views/Chat/AIChatView/AIChatView.swift').read_text(encoding='utf-8')
BAR = (IOS / 'Views/Chat/ChatInputBar.swift').read_text(encoding='utf-8')


class FileFormatTests(unittest.TestCase):
    def test_picker_accepts_office_media_and_archives(self):
        start = PICKER.index('contentTypes: [.image')
        body = PICKER[start:PICKER.index('.zip]', start) + len('.zip]')]
        for ut in ['.presentation', '.spreadsheet', '.html', '.xml', '.commaSeparatedText',
                   '.epub', '.movie', '.audio', '.archive', '.zip']:
            self.assertIn(ut, body, ut)

    def test_attachment_icons_cover_new_types(self):
        self.assertIn('if ["xls", "xlsx", "numbers"].contains(ext)', BAR)
        self.assertIn('if ["ppt", "pptx", "key"].contains(ext)', BAR)
        self.assertIn('if ["html", "htm", "xml", "json", "js", "ts", "css", "py", "swift"].contains(ext)', BAR)
        self.assertIn('if ["epub"].contains(ext)', BAR)
        self.assertIn('if ["mp3", "wav", "m4a", "aac", "flac"].contains(ext)', BAR)
        self.assertIn('if ["zip", "tar", "gz", "7z", "rar", "xz"].contains(ext)', BAR)


if __name__ == '__main__':
    unittest.main()
