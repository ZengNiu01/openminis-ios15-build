#!/usr/bin/env python3
"""Source/geometry contracts; not UIKit or actual screen verification."""
from pathlib import Path
import unittest
R=Path(__file__).resolve().parents[1]
N=(R/'src/ios/DevelopmentKit/DevelopmentNavigation.swift').read_text()
F=(R/'src/ios/Views/ContentView/ContentView+FAB.swift').read_text()
class HomeButtons(unittest.TestCase):
 def test_companion_56pt_and_neighbor_gap_4pt(self):
  size=56;edge=16;gap=4;inner=edge+size+gap+size/2
  self.assertEqual(inner,104)
  for width in [320,375,390,430,768]:
   left=edge+size/2;right=width-edge-size/2
   self.assertEqual((inner-size/2)-(left+size/2),gap)
   self.assertEqual((right-size/2)-(width-inner+size/2),gap)
   self.assertGreaterEqual((width-inner-size/2)-(inner+size/2),0)
  self.assertIn('let companionCenter: CGFloat = 16 + 56 + 4 + 28',N)
 def test_new_and_project_positions_follow_outer_fab_sides(self):
  self.assertIn('fabOnLeft ? geometry.size.width - companionCenter : companionCenter, y: 28',N)
  self.assertIn('fabOnLeft ? companionCenter : geometry.size.width - companionCenter, y: 28',N)
  self.assertIn('DevelopmentFloatingActions(fabOnLeft: fabOnLeft)',F)
  self.assertNotIn('.padding(.horizontal, 78)',F)
 def test_uses_same_real_surface_and_icon_alignment(self):
  floating=N.split('/// Bottom-edge menus',1)[0]
  self.assertEqual(floating.count('ContentView.fabCircleSurface('),2)
  self.assertEqual(floating.count('.frame(width: 56, height: 56)'),2)
  self.assertEqual(floating.count('.font(.system(size: 22, weight: .semibold))'),2)
  self.assertIn('static func fabCircleSurface<Icon: View>',F)
  self.assertNotIn('private static func fabCircleSurface<Icon: View>',F)
  self.assertIn('.modifier(DevelopmentProjectMenuOrder())',floating)
if __name__=='__main__':unittest.main(verbosity=2)
