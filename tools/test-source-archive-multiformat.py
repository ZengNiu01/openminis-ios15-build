#!/usr/bin/env python3
"""Execute compiled C libarchive/zlib probe and source contracts. NOT Swift execution.
Python only creates fixtures and orchestrates the actual native decoder calls.
"""
from pathlib import Path
import gzip,bz2,lzma,tarfile,io,zipfile,subprocess,tempfile,unittest,json,hashlib,os,shutil
R=Path(__file__).resolve().parents[1]
S=R/'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinEnvironment'
OUT=R/'docs/verification/source-archive-multiformat-20261209'
OUT.mkdir(parents=True,exist_ok=True)
class NativeFormatTests(unittest.TestCase):
 @classmethod
 def setUpClass(cls):
  cls.tmp=tempfile.TemporaryDirectory();cls.root=Path(cls.tmp.name);cls.probe=cls.root/'probe'
  subprocess.run(['cc','-Wall','-Wextra','-Werror',str(R/'tools/source-archive-libarchive-probe.c'),'-larchive','-lz','-o',str(cls.probe)],check=True)
  stream=io.BytesIO()
  with tarfile.open(fileobj=stream,mode='w',format=tarfile.PAX_FORMAT) as t:
   for name in ['./','./repo/']:
    v=tarfile.TarInfo(name);v.type=tarfile.DIRTYPE;t.addfile(v)
   v=tarfile.TarInfo('./repo/a.c');data=b'int value;\n';v.size=len(data);t.addfile(v,io.BytesIO(data))
   v=tarfile.TarInfo('./repo/'+'long'*40);v.size=7;t.addfile(v,io.BytesIO(b'payload'))
   v=tarfile.TarInfo('./repo/link');v.type=tarfile.SYMTYPE;v.linkname='a.c';t.addfile(v)
  cls.tar=stream.getvalue();cls.data={
   'none':cls.tar,'gzip':gzip.compress(cls.tar),'xz':lzma.compress(cls.tar),
   'bzip2':bz2.compress(cls.tar),'zstd':subprocess.run(['zstd','-q','-c'],input=cls.tar,capture_output=True,check=True).stdout}
  zipdata=io.BytesIO()
  with zipfile.ZipFile(zipdata,'w',zipfile.ZIP_DEFLATED) as z:z.writestr('repo/a.c',b'int value;\n')
  cls.data['zip']=zipdata.getvalue();cls.evidence=[]
 @classmethod
 def tearDownClass(cls):
  (OUT/'native-format-results.json').write_text(json.dumps({'scope':'Compiled C API probe linked to local libarchive/zlib. Not production Swift/XPC execution.','results':cls.evidence,'swiftProductionFixtures':'SKIP: no Swift/Xcode/Apple SDK in this host'},indent=2)+'\n')
  cls.tmp.cleanup()
 def run_probe(self,mode,kind,data,ok=True,label=''):
  p=self.root/'input';p.write_bytes(data)
  result=subprocess.run([str(self.probe),mode,kind,str(p)],capture_output=True,text=True)
  self.evidence.append({'label':label or mode+':'+kind,'expectedSuccess':ok,'exitCode':result.returncode,'output':result.stdout.strip(),'diagnostic':result.stderr.strip()})
  self.assertEqual(result.returncode==0,ok,result.stdout+result.stderr)
  return json.loads(result.stdout) if result.returncode==0 else None
 def test_each_container_and_filter_drains_payload(self):
  for kind,data in self.data.items():
   with self.subTest(kind=kind):
    row=self.run_probe('tar',kind,data)
    self.assertEqual(row['entries'],1 if kind=='zip' else 5)
    self.assertEqual(row['bytes'],11 if kind=='zip' else 18)
 def test_raw_filter_reads_full_tar_not_just_first_end_block(self):
  for kind,data in self.data.items():
   if kind=='zip':continue
   with self.subTest(kind=kind):
    row=self.run_probe('raw',kind,data)
    self.assertEqual(row['bytes'],len(self.tar));self.assertEqual(row['inputConsumed'],len(data))
 def test_wrong_compression_is_rejected_by_detected_filter(self):
  for actual,data in self.data.items():
   for expected in self.data:
    if actual==expected:continue
    with self.subTest(actual=actual,expected=expected):self.run_probe('tar',expected,data,False,actual+' as '+expected)
 def test_truncated_compressed_streams_rejected(self):
  for kind,data in self.data.items():
   if kind in ('none','zip'):continue
   with self.subTest(kind=kind):self.run_probe('raw',kind,data[:-7],False,'truncated '+kind)
 def test_compressed_trailing_junk_rejected(self):
  for kind,data in self.data.items():
   if kind in ('none','zip'):continue
   with self.subTest(kind=kind):self.run_probe('raw',kind,data+b'trailing junk',False,'trailing '+kind)
 def test_gzip_crc_and_isize_and_multi_member_rejected(self):
  for offset in (8,4):
   data=bytearray(self.data['gzip']);data[-offset]^=1
   self.run_probe('raw','gzip',data,False,'gzip trailer '+str(offset))
  self.run_probe('raw','gzip',self.data['gzip']*2,False,'concatenated gzip')
 def test_corrupt_filter_payload_rejected(self):
  for kind,data in self.data.items():
   if kind in ('none','zip'):continue
   broken=bytearray(data);broken[len(data)//2]^=255
   with self.subTest(kind=kind):self.run_probe('raw',kind,broken,False,'corrupt '+kind)
 def test_single_compressed_file_is_not_tar(self):
  for kind,data in [('gzip',gzip.compress(b'hello world')),('xz',lzma.compress(b'hello world'))]:self.run_probe('tar',kind,data,False,'single text '+kind)
 def test_uploaded_sample_real_decoders(self):
  p=Path(os.environ.get('APELIN_SOURCE_ARCHIVE_FIXTURE','/var/minis/attachments/uploads/GitHubTweakTemplate-v1.tar.gz'))
  if not p.exists():self.skipTest('supplied attachment not present; set APELIN_SOURCE_ARCHIVE_FIXTURE')
  data=p.read_bytes();self.assertEqual(len(data),9162)
  self.assertEqual(hashlib.sha256(data).hexdigest(),'357bcd0cd3b0918fa67f668c5a12ed205a7a37f8c142982c1ebe1958a8a66783')
  row=self.run_probe('raw','gzip',data);self.assertEqual(row['bytes'],38400)
  row=self.run_probe('tar','gzip',data);self.assertEqual(row['entries'],19);self.assertEqual(row['bytes'],24371)
class ProductionSourceContracts(unittest.TestCase):
 def test_allowlist_suffix_magic_and_runtime_detection(self):
  s=(S/'SourceArchiveFormat.swift').read_text()
  for suffix in ['.zip','.tar','.tar.gz','.tgz','.tar.xz','.txz','.tar.bz2','.tbz2','.tar.zst','.tzst']:self.assertIn('"'+suffix+'"',s)
  for term in ['archive_format(archive)','archive_filter_code','archive_filter_count','filter == ARCHIVE_OK','validateMagic']:self.assertIn(term,s)
  self.assertNotIn('format_all',s);self.assertNotIn('filter_all',s)
 def test_raw_tar_validates_metadata_payload_and_end_markers(self):
  s=(S/'SourceTARDirectory.swift').read_text()
  for term in ['case 120, 103, 76, 75','try pax(payload','pendingExtension','checksum == sum','offset + 1024 <= end','bytes.allSatisfy','TAR hard links','TAR metadata exceeds','TAR entry exceeds','archive_filter_bytes(archive, -1)','inflateInit2_','Z_STREAM_END','trailing data after gzip','PAX size overrides','duplicate PAX key']:self.assertIn(term,s)
 def test_strict_policy_and_snapshot_are_shared(self):
  s=(S/'ArchiveExtractor.swift').read_text();i=(S/'SourceArchiveImport.swift').read_text()
  for term in ['sourceFormat != nil','!strictSource && status == ARCHIVE_WARN','archive_entry_hardlink(entry) == nil','consumeEmpty','fileBytes != size','seen.insert(relative)','O_EXCL | O_NOFOLLOW','maximumDepth']:self.assertIn(term,s)
  for term in ['SourceZIPDirectory.validate','SourceTARDirectory.validate','before.st_mtimespec','before.st_ctimespec','rewind validated source snapshot','TransferTree.collect','RENAME_EXCL']:self.assertIn(term,i)
 def test_production_swift_fixture_coverage_is_explicit(self):
  s=(R/'DevKit/Apelin/Packages/ApelinKit/Tests/ApelinEnvironmentTests/SourceArchiveTests.swift').read_text()
  for term in ['testEverySupportedSuffix','testGzipCRC','testGNUlongname','testTarRejectsMetadata','testTarEndMarker','testUploadedTemplate','testTarValidatorEnforcesQuota']:self.assertIn(term,s)
  # C probe/source contracts never substitute for the native package harness.
  # On an Apple host run: swift test --filter SourceArchiveTests (documented in README).
  self.assertIn('XCTSkip',s)
if __name__=='__main__':unittest.main(verbosity=2)
