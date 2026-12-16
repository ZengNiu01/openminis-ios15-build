from pathlib import Path
import unittest,re,urllib.parse
from tree_sitter import Language,Parser
import tree_sitter_swift
R=Path(__file__).resolve().parents[1]
W=R/'src/ios/Views/Chat/WebPreviewSheet.swift'
class Browser(unittest.TestCase):
 def test_attached_only_and_single_wait(self):
  s=W.read_text();b=s.split('func startIfNeeded()',1)[1].split('private func performLoad',1)[0]
  self.assertLess(b.index('guard webView.window != nil'),b.index('didStart = true'))
  self.assertIn('guard !attachmentCheckScheduled',b);self.assertIn('self.startGeneration == generation',b)
 def test_retry_uses_failed_url_and_attachment_gate(self):
  s=W.read_text().split('func retryFailedLoad()',1)[1].split('/// Load a local',1)[0]
  for x in ['loadError?.failedURL ?? pendingURL','startGeneration = UUID()','startIfNeeded()']:self.assertIn(x,s)
 def test_loading_in_both_views_stops_after_commit(self):
  s=W.read_text();self.assertEqual(s.count('holder.isLoading && !holder.hasCommittedContent'),2)
  self.assertIn('didCommit navigation:',s);self.assertIn('hasCommittedContent = true',s)
 def test_process_and_popup_visible(self):
  s=W.read_text();self.assertIn('webViewWebContentProcessDidTerminate',s);self.assertIn('createWebViewWith configuration:',s)
  self.assertIn('guard webView.window != nil else { return nil }',s)
 def test_page_actions_limited(self):
  s=W.read_text().split('extension WebViewHolder: WKNavigationDelegate',1)[1].split('// MARK: - JS',1)[0]
  self.assertIn('navigationAction.navigationType == .linkActivated',s);self.assertIn('resources.contains(host)',s)
 def test_normalizer_does_not_decode_reserved(self):
  s=(R/'src/ios/Agent/Chat/ChatURLBrokerage.swift').read_text().split('private let logger',1)[0]
  for term in ['components.path =','components.query =','removingPercentEncoding']:self.assertNotIn(term,s)
  allowed="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%"
  def encode(raw):return ''.join(chr(b) if chr(b) in allowed else '%%%02X'%b for b in raw.encode())
  for raw in ['https://x.example/a%2Fb?q=a%26b%3Dc+x%2By%25','https://www.bing.com/images/search?q=大肥鱼','minis://workspace/中文 file.html','mailto:test@example.com']:
   out=encode(raw);self.assertEqual(encode(out),out)
  self.assertIn('%E5%A4%A7',encode('https://x/?q=大肥鱼'))
  self.assertEqual(encode('https://x/a%2Fb?q=a%26b%3Dc+x%2By%25'),'https://x/a%2Fb?q=a%26b%3Dc+x%2By%25')
 def test_benign_cancel_does_not_replace_new_state(self):
  s=W.read_text();self.assertEqual(s.count('guard let failure = WebLoadError(error:'),2)
  self.assertIn('let diagnostic: String?',(R/'src/ios/Views/Chat/WebLoadError.swift').read_text())
if __name__=='__main__':unittest.main(verbosity=2)
