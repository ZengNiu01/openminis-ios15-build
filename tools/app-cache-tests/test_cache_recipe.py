from pathlib import Path
import importlib.util,tempfile,unittest
ROOT=Path(__file__).resolve().parents[2]
spec=importlib.util.spec_from_file_location('app_recipe',ROOT/'tools/minis-cache-build.py');m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
class RecipeTests(unittest.TestCase):
 def test_accepts_explicit_argv_not_shell_text(self):
  m.check_command({'argv':['/native/swift','build','--triple','arm64-apple-ios16.0'],'cwd':'@ROOT@'})
  for cmd in ({'argv':'swift build'},{'argv':[]},{'argv':['xcodebuild','build']},{'argv':['/usr/bin/xcrun','swiftc']},{'argv':['swift','bad\narg']}):
   with self.subTest(cmd=cmd),self.assertRaises(m.CacheError):m.check_command(cmd)
 def test_invalid_environment_rejected(self):
  with self.assertRaises(m.CacheError):m.check_command({'argv':['make'],'environment':'string'})
 def test_load_rejects_incomplete_recipe_before_build(self):
  import json
  with tempfile.TemporaryDirectory() as t:
   p=Path(t)/'r.json';p.write_text(json.dumps({'schemaVersion':1,'modules':[]}))
   with self.assertRaises(m.CacheError):m.load(p,ROOT)
 def test_toolchain_and_root_are_not_installed_by_planning(self):
  text=(ROOT/'tools/minis-cache-build.py').read_text();self.assertNotIn('xcodebuild -',text);self.assertIn("'minisCompiled':False",text);self.assertIn('d.Driver(plan_args)',text);self.assertIn("'GOPROXY':'off'",text)
if __name__=='__main__':unittest.main()
