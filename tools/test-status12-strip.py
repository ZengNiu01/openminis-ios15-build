from pathlib import Path
import unittest,json
from tree_sitter import Language,Parser
import tree_sitter_swift
R=Path(__file__).resolve().parents[1];D=R/'src/ios/DevelopmentKit'
class StatusUI(unittest.TestCase):
 def test_new_views_parse(self):
  parser=Parser(Language(tree_sitter_swift.language()))
  for n in ['ChatRunStatusStrip.swift','ChatRunControlPanel.swift','ChatRunStatusMetrics.swift','ChatExecutionControl.swift']:
   self.assertFalse(parser.parse((D/n).read_bytes()).root_node.has_error,n)
 def test_independent_row_and_measured_avoidance(self):
  a=(R/'src/ios/Views/Chat/AIChatView/AIChatView+MessagesArea.swift').read_text();b=(R/'src/ios/Views/Chat/AIChatView/AIChatView.swift').read_text()
  self.assertLess(a.index('FloatingToolBar('),a.index('ChatRunStatusStrip(vm: vm)'))
  self.assertIn('VStack(spacing: 0) { floatingToolPreview }',b)
  self.assertIn('floatingBarHeight = newH',b)
  self.assertIn('inputBarHeight + max(12, floatingBarHeight)',a)
  self.assertNotIn('.offset(y: 14)',a)
 def test_white_labels_yellow_lightning(self):
  s=(D/'ChatRunStatusStrip.swift').read_text()
  self.assertIn('.foregroundColor(.white)',s)
  bolt=s.split('private var lightning:',1)[1].split('private var separator:',1)[0]
  self.assertIn('.foregroundColor(.yellow)',bolt);self.assertIn('showControlPanel = true',bolt)
 def test_no_fixed_indicators(self):
  s=(D/'ChatRunStatusStrip.swift').read_text()
  for term in ['snapshot.contextFraction','snapshot.toolFraction','snapshot.stateKind','snapshot.tokensPerSecond','snapshot.addedLines','snapshot.removedLines']:self.assertIn(term,s)
  for literal in ['113.7','"3/3"','rotationEffect(.degrees(360))']:self.assertNotIn(literal,s)
  self.assertIn('case .waitingForConfirmation: return .yellow',s)
  self.assertIn('usesTwoRows(snapshot) ? 92 : 44',s)
 def test_panel_real_actions_and_complete_text(self):
  s=(D/'ChatRunControlPanel.swift').read_text()
  for term in ['execution.setMode(mode, for: sid)','execution.setStyle(style, vm: vm)','execution.approveOnce(for: sid)','execution.canApproveOnce(for: sid)','DevelopmentNativeSettingsPermissionsView()','vm.cancel()','job.target.parentSessionId == session','fixedSize(horizontal: false, vertical: true)']:self.assertIn(term,s)
  self.assertNotIn('.fast',s);self.assertNotIn('.deep',s)
 def test_step_wait_status(self):
  s=(D/'ChatRunStatusMetrics.swift').read_text();self.assertIn('!ChatExecutionControl.shared.pending(for: executionControlSessionID).isEmpty',s)
 def test_asset_real_dimensions(self):
  from PIL import Image
  a=R/'src/ios/Assets.xcassets/LeatherRunStatus.imageset';meta=json.loads((a/'Contents.json').read_text());self.assertEqual(meta['images'][0]['scale'],'3x')
  im=Image.open(a/'leather-run-status.png');self.assertEqual(im.size,(1800,148));self.assertEqual(im.mode,'RGBA')
if __name__=='__main__':unittest.main(verbosity=2)
