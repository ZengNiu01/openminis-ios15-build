import importlib.util,json,hashlib,struct,tempfile,unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[2]
spec=importlib.util.spec_from_file_location('stage',ROOT/'tools/minis-stage.py')
s=importlib.util.module_from_spec(spec);spec.loader.exec_module(s)
class StageTests(unittest.TestCase):
    def test_profiles_match_runtime(self):
        p=json.loads((ROOT/'Packaging/MinisDevKit/profiles.json').read_text())
        app=(ROOT/'DevKit/Apelin/Shared/Protocol/AppProtocol.swift').read_text()
        worker=(ROOT/'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinProtocol/Worker/WorkerRole.swift').read_text()
        self.assertIn('/Applications/'+p['appBundle']+'/'+p['appExecutable'],app)
        self.assertIn('/'+p['workerDirectory']+'/',worker)
        self.assertEqual(p['bootstrapProfiles']['rootless'],{'prefix':'/var/jb','architecture':'iphoneos-arm64'})
        self.assertEqual(p['bootstrapProfiles']['roothide'],{'prefix':'','architecture':'iphoneos-arm64e'})
    def test_entitlements_preserve_container_and_service_identity(self):
        import plistlib
        p=plistlib.loads((ROOT/'Packaging/MinisDevKit/Minis.entitlements').read_bytes())
        # platform-application is deliberately absent in 1.15.45 (WebContent
        # startup A/B against iOS 16.1.1); the rest of the identity must hold.
        for name in ('com.zengniu.minis.devkit.client','com.apple.private.security.no-sandbox'):
            self.assertIs(p[name],True)
        self.assertNotIn('com.apple.private.security.no-container',p)
        self.assertEqual(p['com.apple.security.application-groups'],['group.com.zengniu.minis.app'])
        self.assertIn('com.zengniu.minis.devkit.service',p['com.apple.security.exception.mach-lookup.global-name'])
    def test_report_requires_real_success_and_binds_output(self):
        with tempfile.TemporaryDirectory() as t:
            t=Path(t);report=t/'r.json';output=t/'program'
            output.write_bytes(struct.pack('<8I',0xfeedfacf,0x100000c,0,2,1,8,0,0)+bytes(8))
            src='tools/minis-stage.py'
            row={'schemaVersion':1,'buildAttempted':False,'compilationSucceeded':False,'sourceInputs':[{'path':src,'sha256':s.digest(ROOT/src)}],'outputs':[{'path':str(output),'sha256':s.digest(output)}]}
            report.write_text(json.dumps(row))
            with self.assertRaises(s.StageError):s.checked_report(report,[output])
            row.update(buildAttempted=True,compilationSucceeded=True);report.write_text(json.dumps(row))
            self.assertTrue(s.checked_report(report,[output])) # fixture validation only
            output.write_bytes(output.read_bytes()+b'changed')
            with self.assertRaises(s.StageError):s.checked_report(report,[output])
    def test_tree_requires_exact_manifest(self):
        with tempfile.TemporaryDirectory() as t:
            t=Path(t);p=t/'one';p.write_text('fixture')
            report={'outputs':[{'path':str(p),'sha256':s.digest(p)}]}
            s.bind_tree(report,t)
            (t/'extra').write_text('unexpected')
            with self.assertRaises(s.StageError):s.bind_tree(report,t)
    def test_rejects_fake_header_and_non_arm64(self):
        with tempfile.TemporaryDirectory() as t:
            p=Path(t)/'program'
            for data in (b'\xcf\xfa\xed\xfe',struct.pack('<8I',0xfeedfacf,0x1000007,0,2,1,8,0,0)+bytes(8)):
                p.write_bytes(data)
                with self.assertRaises(s.StageError):s.binary(p)
    def test_reference_packager_fails_before_build(self):
        import subprocess
        result=subprocess.run(['sh',str(ROOT/'DevKit/Apelin/Scripts/package-deb.sh')],capture_output=True)
        self.assertEqual(result.returncode,78)
        self.assertIn(b'reference-only',result.stderr)
if __name__=='__main__':unittest.main()
