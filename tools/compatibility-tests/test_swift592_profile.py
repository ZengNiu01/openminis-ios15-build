"""External Swift5.9.2 profile routing, using mock --version replies only."""
from pathlib import Path
import hashlib
import importlib.util
import json
import plistlib
import subprocess
import tempfile
import types
import unittest
from unittest.mock import patch
ROOT=Path(__file__).resolve().parents[2]
def load(file,name):
    s=importlib.util.spec_from_file_location(name,ROOT/'tools'/file)
    m=importlib.util.module_from_spec(s);s.loader.exec_module(m);return m
M=load('minis-compatibility.py','profile592')
O=load('minis-device-build.py','orchestrator592')
PROFILE='roothide-swift5.9.2-sdk17.2'

class Swift592ProfileTests(unittest.TestCase):
    def sdk(self):
        temp=tempfile.TemporaryDirectory();self.addCleanup(temp.cleanup)
        p=Path(temp.name);(p/'SDKSettings.plist').write_bytes(plistlib.dumps({'CanonicalName':'iphoneos17.2','Version':'17.2'}));return p
    def value(self,version='5.9.2',inspect=False,host='16.1.1'):
        response=subprocess.CompletedProcess([],0,stdout='Swift version '+version+'\n',stderr='')
        with patch.object(M.subprocess,'run',return_value=response) as run:
            value=M.report(ROOT,self.sdk(),'/native/swiftc-5.9.2',inspect,host={'deviceIOS':True,'nativeDarwinArm64':True,'version':host},profile_name=PROFILE)
        return value,run.call_count
    def statuses(self,value):return {x['id']:x['status'] for x in value['checks']}
    def test_external_profile_does_not_inherit_stock_swift510_floor(self):
        value,calls=self.value();self.assertEqual(calls,1)
        self.assertEqual(self.statuses(value)['host.swiftMinimum'],'observed')
        self.assertEqual(self.statuses(value)['compiler.swift592'],'observed')
        self.assertNotIn('compiler.swift510',self.statuses(value))
        self.assertFalse(value['fullAppCompatibilityVerified']);self.assertFalse(value['sourceBuildReady'])
    def test_exact_swift_version_is_required(self):
        for version in ('5.9.1','5.10','6.1'):
            with self.subTest(version=version):
                value,calls=self.value(version);self.assertEqual(calls,1)
                self.assertEqual(self.statuses(value)['compiler.swift592'],'blocked')
    def test_inspection_does_not_run_compiler_or_promote_reported_pass(self):
        value,calls=self.value(inspect=True);self.assertEqual(calls,0)
        self.assertTrue(value['latestDeviceReport']['reportedFoundationUIKitSwiftUITypecheckPassed'])
        self.assertFalse(value['latestDeviceReport']['fullApplicationLinked'])
        self.assertFalse(value['latestDeviceReport']['compilerPackageSHA256BoundToDevice'])
        self.assertFalse(value['compiler']['queried']);self.assertFalse(value['sourceBuildReady'])
    def test_unreported_older_host_is_not_assumed_supported(self):
        value,calls=self.value(host='16.0');self.assertEqual(calls,0)
        self.assertEqual(self.statuses(value)['host.swiftMinimum'],'blocked')
    def test_screenshot_bytes_are_bound_and_package_proof_remains_separate(self):
        profile=json.loads((ROOT/'Packaging/MinisDevKit/compatibility-swift592.json').read_text())
        evidence=profile['latestDeviceReport']
        self.assertEqual(hashlib.sha256((ROOT/evidence['evidencePNG']).read_bytes()).hexdigest(),evidence['evidenceSHA256'])
        self.assertIn('summary',profile['evidenceKind'])
        self.assertFalse(profile['deviceBuildVerified'])
    def test_orchestrator_enforces_bootstrap_and_does_not_ignore_source_blockers(self):
        for selected,bootstrap in ((PROFILE,'rootless'),('dopamine-rootless-clt15.3','roothide'),('unknown','roothide')):
            with self.subTest(selected=selected),self.assertRaises(O.BuildError):
                O.compatibility_check(selected,bootstrap,Path('/sdk'),'/swiftc')
        block={'checks':[{'id':'source.external','kind':'source','status':'blocked'}]}
        with patch.object(O,'module',return_value=types.SimpleNamespace(report=lambda *a,**k:block)):
            with self.assertRaisesRegex(O.BuildError,'source.external'):
                O.compatibility_check(PROFILE,'roothide',Path('/sdk'),'/swiftc')
    def test_orchestrator_passes_selected_profile_to_real_diagnostics(self):
        seen={}
        def report(*a,**kw):seen.update(kw);return {'checks':[],'fullAppCompatibilityVerified':False}
        with patch.object(O,'module',return_value=types.SimpleNamespace(report=report)):
            result=O.compatibility_check(PROFILE,'roothide',Path('/sdk'),'/swiftc')
        self.assertEqual(seen['profile_name'],PROFILE);self.assertFalse(result['fullAppCompatibilityVerified'])

if __name__=='__main__':unittest.main()
