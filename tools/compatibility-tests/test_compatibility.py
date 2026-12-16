import importlib.util,json,plistlib,tempfile,unittest
from pathlib import Path
from unittest.mock import patch
ROOT=Path(__file__).resolve().parents[2]
s=importlib.util.spec_from_file_location('clt_compat',ROOT/'tools/minis-compatibility.py');m=importlib.util.module_from_spec(s);s.loader.exec_module(m)
class CompatibilityTests(unittest.TestCase):
 def sdk(self,version):
  temp=tempfile.TemporaryDirectory();self.addCleanup(temp.cleanup);p=Path(temp.name);(p/'SDKSettings.plist').write_bytes(plistlib.dumps({'CanonicalName':'iphoneos'+version,'Version':version}));return p
 def statuses(self,value):return {x['id']:x['status'] for x in value['checks']}
 def test_sdk_172_is_verified_choice_175_is_outside_ceiling(self):
  d=m.report(ROOT,inspect_only=True);choices={x['version']:x for x in d['SDKChoices']};self.assertTrue(choices['17.2']['preferred']);self.assertTrue(choices['17.2']['verifiedCLT153Pair']);self.assertFalse(choices['17.5']['withinCLTDeclaredCeiling']);self.assertEqual(d['selectedSDK'],'17.2')
 def test_old_host_never_launches_swift(self):
  for v in ('15.8','16.5.1','17.0','17.3'):
   with self.subTest(version=v),patch.object(m.subprocess,'run',side_effect=AssertionError('incompatible host launched Swift')):
    d=m.report(ROOT,self.sdk('17.2'),'/device/swiftc',host={'nativeDarwinArm64':True,'deviceIOS':True,'version':v})
    self.assertEqual(self.statuses(d)['host.swiftMinimum'],'blocked');self.assertFalse(d['compiler']['queried'])
 def test_compatible_host_queries_exact_compiler(self):
  import subprocess
  response=subprocess.CompletedProcess(['/device/swiftc','--version'],0,stdout='Apple Swift version 5.10 (swiftlang)\n',stderr='')
  with patch.object(m.subprocess,'run',return_value=response) as run:
   d=m.report(ROOT,self.sdk('17.2'),'/device/swiftc',host={'nativeDarwinArm64':True,'deviceIOS':True,'version':'17.3.1'})
   self.assertEqual(self.statuses(d)['compiler.swift510'],'observed');self.assertEqual(run.call_count,1)
 def test_175_rejected_and_old_sdk_not_silently_selected(self):
  for v in ('17.5','16.1','15.2'):
   d=m.report(ROOT,self.sdk(v),host={'deviceIOS':False,'version':None})
   self.assertEqual(self.statuses(d)['sdk.selected172'],'blocked')
   if v=='17.5':self.assertEqual(self.statuses(d)['sdk.cltCeiling'],'blocked')
 def test_agent_and_ios15_remain_blocked_after_local_package_backports(self):
  d=m.report(ROOT,inspect_only=True);s=self.statuses(d)
  self.assertEqual(s['source.tools.ApelinAgent'],'blocked')
  for name in ('ApelinFormats','ApelinToolchain','ApelinDiagnostics'):
   self.assertEqual(s['source.tools.'+name],'observed')
  self.assertEqual(s['runtime.ios15'],'blocked');self.assertFalse(d['sourceBuildReady'])
 def test_versions_are_numeric_not_lexical(self):
  self.assertGreater(m.version('17.3.1'),m.version('17.3'));self.assertGreater(m.version('5.10'),m.version('5.9'))
  for v in ('17.bad','17.2;cmd',''):
   with self.assertRaises(ValueError):m.version(v)
 def test_simulator_is_not_device_sdk(self):
  p=self.sdk('17.2');(p/'SDKSettings.plist').write_bytes(plistlib.dumps({'CanonicalName':'iphonesimulator17.2','Version':'17.2'}));self.assertFalse(m.read_sdk(p)['deviceSDK'])
 def test_mainapp_scope_does_not_inherit_agent_or_runestone_compile_floor(self):
  d=m.report(ROOT,inspect_only=True,source_scope='mainapp');s=self.statuses(d)
  self.assertEqual([x['package'] for x in d['sourcePackages']],['ApelinKit'])
  self.assertNotIn('source.tools.ApelinAgent',s);self.assertNotIn('source.tools.Runestone',s)
  self.assertEqual(d['sourceDependencyGraph']['requirements']['selectedManifestToolsVersionLowerBound'],'5.9')
  self.assertEqual(s['source.graph.resolved'],'blocked');self.assertEqual(s['source.manifestEnvelope.tools'],'observed')
  self.assertTrue(d['sourceDependencyGraph']['unresolvedExternalDependencies']);self.assertFalse(d['sourceBuildReady'])
 def test_all_scope_keeps_real_agent_and_separates_language_modes(self):
  d=m.report(ROOT,inspect_only=True);s=self.statuses(d)
  self.assertEqual(d['sourceDependencyGraph']['scope'],'all')
  self.assertEqual(d['sourceDependencyGraph']['requirements']['selectedManifestToolsVersionLowerBound'],'6.1')
  self.assertEqual(s['source.language.ApelinAgent'],'blocked');self.assertEqual(s['source.language.ApelinFormats'],'observed')
  self.assertEqual(s['source.language.ApelinToolchain'],'observed')
  self.assertEqual({x['name'] for x in d['sourceDependencyGraph']['unusedPackages']},{'Runestone'})
 def test_source_inventory_failure_is_blocked_not_empty_success(self):
  graph={'requiredPackages':[],'unusedPackages':[],'unresolvedExternalDependencies':[],'requirements':{},'blockers':[{'code':'synthetic-failure'}],'minimumToolsVersionComplete':False}
  with patch.object(m,'source_graph',return_value=graph):d=m.report(ROOT,inspect_only=True)
  self.assertEqual(self.statuses(d)['source.graph.resolved'],'blocked');self.assertFalse(d['sourceBuildReady'])
 def test_bad_scope_is_not_silently_treated_as_complete_build(self):
  with self.assertRaises(ValueError):m.report(ROOT,inspect_only=True,source_scope='omit-agent')
if __name__=='__main__':unittest.main()
