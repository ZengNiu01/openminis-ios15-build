import argparse,importlib.util,json,plistlib,tempfile,unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
R=Path(__file__).resolve().parents[2]
s=importlib.util.spec_from_file_location('direct',R/'tools/devkit-direct-modules.py');m=importlib.util.module_from_spec(s);s.loader.exec_module(m)
class DirectTests(unittest.TestCase):
 def test_real_production_membership_and_dependency_order(self):
  rows=m.inventory(R);self.assertEqual([r['name'] for r in rows],['ApelinCore','ApelinProtocol','ApelinProject','ApelinToolCore','ApelinToolHost'])
  seen=set()
  for r in rows:
   self.assertLessEqual(set(r['dependencies']),seen);seen.add(r['name'])
   self.assertTrue(r['sources']);self.assertTrue(all('/Sources/'+r['name']+'/' in x['path'] for x in r['sources']))
 def test_exact_commands_plan_and_non_device_refusal(self):
  with tempfile.TemporaryDirectory() as d:
   base=Path(d);sdk=base/'sdk';sdk.mkdir();(sdk/'SDKSettings.plist').write_bytes(plistlib.dumps({'CanonicalName':'iphoneos17.2'}))
   a=argparse.Namespace(root=R,swiftc='/bin/true',sdk=sdk,output=base/'out',report=base/'report.json',target='arm64-apple-ios16.0',resource_dir=None,plan=True)
   self.assertEqual(m.run(a),0);v=json.loads(a.report.read_text());self.assertEqual(len(v['commands']),5);self.assertFalse(v['compilationAttempted']);self.assertFalse(a.output.exists())
   for cmd in v['commands']:
    self.assertIn('--driver-mode=swiftc',cmd);self.assertIn('-emit-object',cmd);self.assertIn('-emit-module',cmd);self.assertNotIn('build',cmd)
   a.plan=False;self.assertEqual(m.run(a),2);v=json.loads(a.report.read_text());self.assertFalse(v['allSelectedModulesCompiled']);self.assertFalse(v['completeAgentBuilt'])
 def test_real_iphone_identifier_is_accepted_without_isa_uname(self):
  for machine in ('iPhone14,3','iPad13,4','arm64','arm64e'):
   with self.subTest(machine=machine),patch.object(m.sys,'platform','darwin'),patch.object(m.os,'uname',return_value=SimpleNamespace(sysname='Darwin',machine=machine)),patch.object(m.Path,'read_bytes',return_value=plistlib.dumps({'ProductName':'iPhone OS','ProductVersion':'16.1.1'})):
    self.assertEqual(m.native_ios_host()['machine'],machine)
 def test_linux_and_macos_and_unknown_hardware_stay_rejected(self):
  for system,platform,machine,product in (('Linux','linux','aarch64','iOS'),('Darwin','darwin','arm64','macOS'),('Darwin','darwin','x86_64','iPhone OS')):
   with self.subTest(system=system,machine=machine,product=product),patch.object(m.sys,'platform',platform),patch.object(m.os,'uname',return_value=SimpleNamespace(sysname=system,machine=machine)),patch.object(m.Path,'read_bytes',return_value=plistlib.dumps({'ProductName':product,'ProductVersion':'16.1.1'})):
    with self.assertRaises(ValueError):m.native_ios_host()
 def test_missing_sdk_rejects_before_compilation(self):
  with tempfile.TemporaryDirectory() as d:
   p=Path(d);a=argparse.Namespace(root=R,swiftc='/bin/true',sdk=p/'missing',output=p/'out',report=p/'r.json',target='arm64-apple-ios16.0',resource_dir=None,plan=True)
   self.assertEqual(m.run(a),2);self.assertFalse(a.output.exists())
if __name__=='__main__':unittest.main()
