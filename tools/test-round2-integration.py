"""Regression checks for imported cloud fixes and diagnostic exit propagation."""
import importlib.util
from pathlib import Path
import shutil,subprocess,tempfile,unittest
from unittest.mock import patch
ROOT=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('cloudthin',ROOT/'scripts/cloud-thin.py');thin=importlib.util.module_from_spec(spec);spec.loader.exec_module(thin)
class Round2Tests(unittest.TestCase):
 def test_static_archive_thin_keeps_architecture_gate(self):
  with tempfile.TemporaryDirectory() as d:
   p=Path(d)/'libarchive';p.write_bytes(b'\xca\xfe\xba\xbe'+b'input')
   def run(argv):
    if '-thin' in argv: Path(argv[-1]).write_bytes(b'!<arch>\n');return ''
    return 'arm64 x86_64' if Path(argv[-1])==p else 'arm64'
   with patch.object(thin,'run',side_effect=run):self.assertTrue(thin.thin_file(p))
   self.assertEqual(p.read_bytes(),b'!<arch>\n')
 def test_bad_static_architecture_does_not_replace_source(self):
  with tempfile.TemporaryDirectory() as d:
   p=Path(d)/'libgit2';original=b'\xca\xfe\xba\xbe'+b'input';p.write_bytes(original)
   def run(argv):
    if '-thin' in argv:Path(argv[-1]).write_bytes(b'!<arch>\n');return ''
    return 'arm64 x86_64'
   with patch.object(thin,'run',side_effect=run),self.assertRaisesRegex(ValueError,'exactly arm64'):thin.thin_file(p)
   self.assertEqual(p.read_bytes(),original)
 def test_diagnostics_preserve_failure_and_full_console(self):
  with tempfile.TemporaryDirectory() as d:
   r=Path(d);(r/'scripts').mkdir();shutil.copyfile(ROOT/'scripts/cloud-diagnostics.sh',r/'scripts/cloud-diagnostics.sh')
   (r/'scripts/cloud-build.sh').write_text('echo "file.swift:12: error: fixture compile failure"; echo "detail"; exit 65\n')
   p=subprocess.run(['bash',str(r/'scripts/cloud-diagnostics.sh')],capture_output=True,text=True)
   self.assertEqual(p.returncode,65);self.assertIn('::error title=Cloud build diagnostic::',p.stdout)
   self.assertIn('detail',(r/'cloud-output/logs/build-console.log').read_text())
 def test_precheck_success_creates_log_without_error_annotation(self):
  with tempfile.TemporaryDirectory() as d:
   r=Path(d);(r/'scripts').mkdir();shutil.copyfile(ROOT/'scripts/cloud-diagnostics.sh',r/'scripts/cloud-diagnostics.sh')
   (r/'scripts/cloud-build.sh').write_text('echo "preflight passed"; exit 0\n')
   p=subprocess.run(['bash',str(r/'scripts/cloud-diagnostics.sh'),'--check'],capture_output=True,text=True)
   self.assertEqual(p.returncode,0);self.assertNotIn('::error',p.stdout);self.assertTrue((r/'cloud-output/logs/precheck-console.log').is_file())
if __name__=='__main__':unittest.main(verbosity=2)
