#!/usr/bin/env python3
"""Real image decoding/hashes plus package/source metadata contracts."""
from pathlib import Path
from PIL import Image
import hashlib,json,unittest
R=Path(__file__).resolve().parents[1]
class Branding(unittest.TestCase):
 def test_primary_catalog_variants_are_opaque_square(self):
  root=R/'src/ios/Assets.xcassets/AppIcon.appiconset'
  catalog=json.loads((root/'Contents.json').read_text())
  self.assertEqual(len(catalog['images']),3)
  for row in catalog['images']:
   im=Image.open(root/row['filename']);self.assertEqual(im.size,(1024,1024));self.assertEqual(im.mode,'RGB');im.verify()
 def test_alternate_icons_keep_same_new_artwork(self):
  root=R/'src/ios/Assets.xcassets/AppIcon.appiconset'
  for name,source in [('AppIcon-Light','Icon-1024'),('AppIcon-LegacyLight','Icon-1024'),('AppIcon-Dark','Icon-1024-Dark'),('AppIcon-LegacyDark','Icon-1024-Dark')]:
   self.assertEqual((R/f'src/ios/Resources/AlternateIcons/{name}.png').read_bytes(),(root/f'{source}.png').read_bytes())
 def test_every_generated_icon_matches_recorded_hash(self):
  record=json.loads((R/'assets/branding/ICON-VERIFICATION.json').read_text())
  self.assertEqual(hashlib.sha256((R/'assets/branding/cow-m-source.png').read_bytes()).hexdigest(),record['sourceSHA256'])
  for n,expected in record['outputs'].items():
   p=R/n;self.assertEqual(hashlib.sha256(p.read_bytes()).hexdigest(),expected,n);Image.open(p).verify()
 def test_repo_overlay_and_package_builders_share_exact_icon(self):
  record=json.loads((R/'Packaging/RepositoryAssets/ICON-DEPLOYMENT.json').read_text())
  url=record['packageIconURL'];self.assertTrue(url.startswith('https://'))
  self.assertEqual((R/'Packaging/RepositoryAssets/depictions/com.zengniu.minis.app/icon.png').read_bytes(),(R/'assets/branding/minis-cow-package-icon.png').read_bytes())
  for n in ['scripts/cloud-package.py','tools/minis-stage.py']:
   self.assertIn('Icon: '+url,(R/n).read_text())
  self.assertFalse(record['remotePublished']);self.assertFalse(record['existingDebsModified'])
if __name__=='__main__':unittest.main(verbosity=2)
