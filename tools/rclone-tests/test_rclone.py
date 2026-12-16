from pathlib import Path
import importlib.util,json,subprocess,sys,tempfile,types,unittest
ROOT=Path(__file__).resolve().parents[2]
spec=importlib.util.spec_from_file_location('rclone_driver',ROOT/'deps/apelin-rclone.py');m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
class RcloneTests(unittest.TestCase):
 def args(self):return types.SimpleNamespace(minimum='16.0',tags='ts_omit_logtail,ts_omit_portmapper',cc="'/path with spaces/clang'",sdk=Path('/sdk with spaces/iPhoneOS.sdk'),work=Path('/tmp/fresh-rclone'),go='go',allow_network=False)
 def test_plan_has_single_ios_archive_no_xcode(self):
  p=m.plan(self.args());self.assertFalse(p['buildSucceeded']);self.assertEqual(p['environment']['GOOS'],'ios');self.assertEqual(p['environment']['GOARCH'],'arm64');self.assertEqual(p['environment']['GOPROXY'],'off');self.assertEqual(p['argv'].count('-buildmode=c-archive'),1);self.assertNotIn('xcrun',str(p));self.assertNotIn('xcodebuild',str(p));self.assertIn("'/path with spaces/clang'",p['environment']['CC']);self.assertIn('go.sum',p['sourceInputs'])
 def test_reject_bad_target_and_acme_tag(self):
  for k,v in (('minimum','16;cmd'),('tags','ts_omit_acme'),('tags','valid,invalid;cmd')):
   a=self.args();setattr(a,k,v)
   with self.assertRaises(m.BuildError):m.plan(a)
 def test_network_requires_explicit_opt_in(self):
  a=self.args();a.allow_network=True;p=m.plan(a);self.assertTrue(p['networkAllowed']);self.assertEqual(p['environment']['GOTOOLCHAIN'],'local');self.assertEqual(p['environment']['GOPROXY'],'https://proxy.golang.org,direct')
 def test_other_host_fails_before_output(self):
  if sys.platform=='darwin':self.skipTest('non-native host test')
  with tempfile.TemporaryDirectory() as t:
   a=self.args();a.work=Path(t)/'not-created'
   with self.assertRaises(m.BuildError):m.build(a)
   self.assertFalse(a.work.exists())
if __name__=='__main__':unittest.main()
