"""Actual source producer negative-input gates and verified real resource checks."""
import hashlib,importlib.util,json,sqlite3,tarfile,tempfile,unittest,zipfile
from pathlib import Path
ROOT=Path(__file__).resolve().parents[2]
s=importlib.util.spec_from_file_location('rootfs_source',ROOT/'deps/prepare-source-rootfs.py');m=importlib.util.module_from_spec(s);s.loader.exec_module(m)
class RootfsSourceTests(unittest.TestCase):
 def test_published_resources_match_producer_record(self):
  report=json.loads((ROOT/'deps/rootfs-source.json').read_text())
  self.assertTrue(report['resourcesProduced']);self.assertFalse(report['guestProgramsExecuted']);self.assertFalse(report['applicationBuilt'])
  self.assertEqual(report['producerSHA256'],m.sha(ROOT/report['producer']))
  for row in report['publishedResources']:self.assertEqual(m.sha(ROOT/row['path']),row['sha256'])
 def test_real_fakefs_metadata_and_guest_binary_are_complete(self):
  with zipfile.ZipFile(ROOT/'deps/resources/alpine-rootfs.zip') as z:
   self.assertIsNone(z.testzip());self.assertTrue(all(n.startswith('alpine-rootfs/') and '..' not in Path(n).parts for n in z.namelist()))
   self.assertFalse(any(n.endswith(('-wal','-shm')) for n in z.namelist()))
   b=z.read('alpine-rootfs/data/bin/busybox');self.assertEqual(b[:6],b'\x7fELF\x02\x01');self.assertEqual(int.from_bytes(b[18:20],'little'),183)
   self.assertEqual(z.read('alpine-rootfs/data/bin/sh'),b'/bin/busybox')
   with tempfile.TemporaryDirectory() as d:
    dbp=Path(d)/'meta.db';dbp.write_bytes(z.read('alpine-rootfs/meta.db'));db=sqlite3.connect('file:'+str(dbp)+'?mode=ro',uri=True)
    try:self.assertEqual(db.execute('pragma integrity_check').fetchone()[0],'ok');self.assertEqual(db.execute('select count(*) from paths').fetchone()[0],520)
    finally:db.close()
 def test_archive_hash_mismatch_and_wrong_architecture_are_rejected(self):
  with tempfile.TemporaryDirectory() as d:
   p=Path(d)/'x.tar.gz'
   with tarfile.open(p,'w:gz') as z:
    info=tarfile.TarInfo('bin/busybox');info.size=0;z.addfile(info)
   with self.assertRaisesRegex(ValueError,'SHA256'):m.check_archive(p,'0'*64)
   with self.assertRaisesRegex(ValueError,'aarch64'):m.check_archive(p,m.sha(p))
 def test_traversal_member_is_rejected_before_conversion(self):
  with tempfile.TemporaryDirectory() as d:
   p=Path(d)/'bad.tar.gz'
   with tarfile.open(p,'w:gz') as z:z.addfile(tarfile.TarInfo('../escape'))
   with self.assertRaisesRegex(ValueError,'unsafe'):m.check_archive(p,m.sha(p))
if __name__=='__main__':unittest.main()
