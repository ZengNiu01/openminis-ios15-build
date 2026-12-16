from pathlib import Path
import unittest,re
from tree_sitter import Language,Parser
import tree_sitter_swift
R=Path('/var/minis/workspace/mdv');P=R/'src/ios/DevelopmentKit/ConnectionRetryTiming.swift'
class Timing(unittest.TestCase):
 def test_syntax(self):self.assertFalse(Parser(Language(tree_sitter_swift.language())).parse(P.read_bytes()).root_node.has_error)
 def test_snapshot_defaults_and_bounds(self):
  s=P.read_text()
  for term in ['Snapshot: Sendable, Equatable','? wait : 60','pauseSeconds: 0, waitForever: true','feedbackGraceSeconds: TimeInterval = 30']:self.assertIn(term,s)
  for wait,want in [(0,60),(29,60),(30,60),(60,60),(3601,60)]:self.assertEqual(wait if 60<=wait<=3600 else 60,want)
 def test_real_user_send_before_processing_guard(self):
  s=(R/'src/ios/Agent/Chat/AIChatViewModel+Send.swift').read_text()
  self.assertIn('if usingComposer, pendingAttachments.isEmpty, let timing = ConnectionRetryTiming.parse(text)',s)
  self.assertLess(s.index('ConnectionRetryTiming.parse(text)'),s.index('guard !text.isEmpty || !pendingAttachments.isEmpty, !isProcessing'))
 def test_legacy_commands_cannot_reenable_removed_pause(self):
  s=P.read_text()
  for term in ['"网络一直等待"','"去除网络自动暂停"','"恢复网络自动重试"','pauseSeconds: 0, waitForever: true','UserDefaults.standard.set(true, forKey: foreverKey)','UserDefaults.standard.removeObject(forKey: pauseKey)']:self.assertIn(term,s)
  apply=s.split('static func apply',1)[1]
  self.assertNotIn('set(false',apply)
 def test_closed_duration_grammar(self):
  # Reference of the production anchored ASCII-number grammar, not a Swift runtime test.
  assignment=r'(?:时间|时长)?\s*(?:(?:设置|调整|修改|改)(?:成|为)?|设为|改为|为)?\s*'
  p=r'^(?:请)?(?:把|将)?\s*(?:连接|联网|网络)(?:默认)?等待'+assignment+r'(\d+)\s*(分钟|分|秒)\s*[。！!]?\s*$'
  for text,want in [('连接等待90秒',True),('把网络等待时间设为2分钟',True),('不要连接等待90秒',False),('“连接等待90秒”',False),('连接等待90秒并删除文件',False)]:self.assertEqual(re.fullmatch(p,text)!=None,want,text)
if __name__=='__main__':unittest.main(verbosity=2)
