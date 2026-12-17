#!/usr/bin/env python3
"""Portable contracts/models, not UIKit rendering or Apple Swift execution."""
from pathlib import Path
import unittest
R=Path(__file__).resolve().parents[1]
class Round7UI(unittest.TestCase):
 def test_per_provider_last_model_preserves_other_models_order(self):
  def ordered(entries,last):return ([last]+[x for x in entries if x!=last]) if last in entries else entries
  a=['newest','second','old'];b=['b-new','b-old'];memory={'A':'old','B':'b-old'}
  self.assertEqual(ordered(a,memory['A']),['old','newest','second'])
  self.assertEqual(ordered(b,memory['B']),['b-old','b-new'])
  self.assertEqual(ordered(a,'removed'),a)
  self.assertEqual(ordered(['newest'],'old'),['newest'])
 def test_only_successful_selection_records_recency(self):
  s=(R/'src/ios/Views/Providers/SessionModelPicker.swift').read_text()
  direct=s.split('private func bindToEntry',1)[1]
  self.assertLess(direct.index('guard let sid'),direct.index('ProviderModelRecency.remember(entry)'))
  self.assertLess(direct.index('store.setBinding(binding'),direct.index('ProviderModelRecency.remember(entry)'))
  tap=s.split('private func handleEntryTap',1)[1].split('private func handleGroupTap',1)[0]
  self.assertNotIn('ProviderModelRecency.remember',tap)
 def test_provider_preference_persists_and_invalidates_cached_order(self):
  s=(R/'src/ios/Views/Providers/UnifiedModelPicker.swift').read_text()
  for t in ['rows[entry.providerInstanceId] = entry.id','UserDefaults.standard.set(rows, forKey: key)','ProviderModelRecency.revision','ProviderModelRecency.ordered(ProviderConfigStore.sortedByReleaseRank(entries)','lastID(for: item.instance.id)']:
   self.assertIn(t,s)
 def test_counter_has_independent_clearance_and_small_downward_offset(self):
  s=(R/'src/ios/Views/Chat/AIChatView/AIChatView+MessagesArea.swift').read_text()
  for t in ['max(80, floatingBarHeight)','? 28 : 0','offset(y: 14)','floatingControlsBottomInset + 92']:
   self.assertIn(t,s)
 def test_digit_roll_uses_fixed_arrow_and_respects_reduce_motion(self):
  s=(R/'src/ios/Views/Chat/AIChatView/AIChatView+MessagesArea.swift').read_text()
  for t in ['arrow.trailingAnchor.constraint(equalTo: trailingAnchor)','roll.type = .push','roll.duration = 0.09','sameLength','UIAccessibility.isReduceMotionEnabled','digits.spacing = 0','RunLoop.main.add(timer, forMode: .common)']:
   self.assertIn(t,s)
 def test_cloud_workflow_builds_current_checkout_without_old_source_parts(self):
  s=(R/'.github/workflows/cloud-round7.yml').read_text()
  self.assertIn('shutil.copytree(checkout, root',s)
  self.assertNotIn("parts = Path('cloud-round6-parts')",s)
  self.assertIn("CLOUD_PACKAGE_VERSION: '1.15.18'",s)
  self.assertIn("CLOUD_MINIMUM_IOS: '15.0'",s)
  self.assertIn('bound.targetProjectID = currentProject',s)
  self.assertIn('rebuild-round6-vad.py',s)
if __name__=='__main__':unittest.main(verbosity=2)
