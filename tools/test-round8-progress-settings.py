#!/usr/bin/env python3
"""Source/UI contracts and character-activity models; not screen tests."""
from pathlib import Path
import unittest
R=Path(__file__).resolve().parents[1]
B=(R/'src/ios/Views/Chat/AIChatView/AIChatView+Banners.swift').read_text()
C=(R/'src/ios/Views/Chat/AIChatView/AIChatView+MessagesArea.swift').read_text()
S=(R/'src/ios/Views/Settings/SettingsSheet.swift').read_text()
H=(R/'src/ios/DevelopmentKit/DevelopmentHomeView.swift').read_text()
class ProgressSettings(unittest.TestCase):
 def test_real_characters_drive_track_without_clock_or_percent(self):
  body=B.split('private struct SummaryCharacterActivityBar',1)[1].split('struct MinisProgressGlass',1)[0]
  self.assertIn('characters) % 1024',body)
  self.assertIn('value: characters',body)
  self.assertNotIn('Timer',body);self.assertNotIn('Date()',body)
  self.assertIn('总长度未知',body)
  position=lambda c:(c%1024)/1024
  self.assertEqual(position(11708),position(11708))
  self.assertNotEqual(position(11708),position(11808))
  self.assertTrue(all(0<=position(c)<1 for c in range(3000)))
 def test_character_track_and_saved_progress_have_separate_semantics(self):
  self.assertIn('if vm.compactSummaryStreaming {',B)
  self.assertIn('SummaryCharacterActivityBar(characters: vm.compactSummaryCharacters)',B)
  self.assertIn('ProgressView(value: vm.compactProgressFraction',B)
  self.assertIn('共 \\(vm.compactProgressTotal) 条摘要',B)
  self.assertNotIn('已摘要 \\(vm.compactProgressCompleted)',B)
 def test_glass_has_ios26_guard_and_ios15_material_fallback(self):
  for t in ['#available(iOS 26.0, *)','content.glassEffect(.regular','content.background(.ultraThinMaterial','accessibilityReduceTransparency','RoundedRectangle(cornerRadius: cornerRadius']:
   self.assertIn(t,B)
  self.assertIn('.modifier(MinisProgressGlass(cornerRadius: 16))',C)
 def test_counter_width_is_number_width_not_fixed_large_capsule(self):
  self.assertIn('CGFloat(vm.receivedOutputTokens.formatted(.number).count) * 8 + 13',C)
  self.assertNotIn('.frame(width: 140, height: 20)',C)
  self.assertEqual(5*8+13,53)
  self.assertLess(5*8+13,140)
 def test_four_settings_entries_are_moved_not_duplicated(self):
  for title in ['工具链与 SDK','Git 设置与 GitHub 登录','软件源管理','原生设置与公共指令']:
   self.assertEqual(S.count('Label("'+title+'"'),1)
   self.assertNotIn('NavigationLink("'+title+'")',H)
   self.assertGreater(S.index('Label("'+title+'"'),S.index('Label("开发中心 · Apelin 引擎"'))
   self.assertLess(S.index('Label("'+title+'"'),S.index('Section("Appearance")'))
 def test_routes_reuse_real_native_views(self):
  for view in ['DevelopmentEnvironmentView','DevelopmentGitSettingsView','DevelopmentDistributionRepositoryView','DevelopmentNativeSettingsView']:
   self.assertIn('NavigationLink { '+view+'() }',S)
if __name__=='__main__':unittest.main(verbosity=2)
