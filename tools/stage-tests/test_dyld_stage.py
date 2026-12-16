"""Final stager path audits are portable fixtures, never device signing/install."""
from pathlib import Path
import importlib.util
import struct
import tempfile
import unittest
TOOLS = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('stage_dyld_test', TOOLS/'minis-stage.py')
s = importlib.util.module_from_spec(spec); spec.loader.exec_module(s)

class StageDyldTests(unittest.TestCase):
    def test_incomplete_legacy_fixture_cannot_pass_final_payload_audit(self):
        with tempfile.TemporaryDirectory() as t:
            p = Path(t)/'app'; p.write_bytes(struct.pack('<8I',0xfeedfacf,0x100000c,0,2,1,8,0,0)+bytes(8))
            with self.assertRaises(s.StageError): s.audit_dyld(Path(t), '')

    def test_actual_minimum_os_is_enforced_by_final_stager(self):
        with tempfile.TemporaryDirectory() as t:
            p = Path(t)/'app'
            for version, accepted in ((0x0f0000, True), (0x0f0100, False), (0x100000, False)):
                p.write_bytes(struct.pack('<8I',0xfeedfacf,0x100000c,0,2,1,24,0,0)+struct.pack('<6I',0x32,24,2,version,0x110200,0))
                if accepted: self.assertTrue(s.audit_dyld(Path(t),'')['packagedPathClosureVerified'])
                else:
                    with self.assertRaises(s.StageError): s.audit_dyld(Path(t),'')

    def test_no_debian_publication_precedes_path_audit(self):
        text = (TOOLS/'minis-stage.py').read_text()
        body = text.split('def stage(args):',1)[1]
        self.assertLess(body.index('dyld_audit=audit_dyld('), body.index("temporary=work/'result.deb'"))
        self.assertIn("'dyldAudit':dyld_audit", body)
        self.assertIn("'loginProfileSHA256':digest(profile_dest)", body)

    def test_login_profile_is_preserved_in_isolated_package(self):
        text = (TOOLS/'minis-stage.py').read_text()
        self.assertIn("profile_dest=installed/'etc/profile.d/com.zengniu.minis.devkit.sh'", text)
        self.assertIn('shutil.copyfile(regular(profile_script),profile_dest)', text)
        profile = (TOOLS.parent/'DevKit/Apelin/Packaging/profile.d/com.zengniu.minis.devkit.sh').read_text()
        self.assertIn('${APELIN_TOOLCHAIN_BIN:-}', profile)
        self.assertNotIn('/var/jb', profile)
        self.assertNotIn('.jbroot-', profile)

if __name__ == '__main__': unittest.main()
