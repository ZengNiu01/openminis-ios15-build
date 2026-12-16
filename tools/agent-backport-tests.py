#!/usr/bin/env python3
"""Python provenance-tool tests only; no simulated Swift success."""
import importlib.util, io, json, pathlib, tarfile, tempfile, unittest
SPEC=importlib.util.spec_from_file_location('agent_audit',pathlib.Path(__file__).with_name('agent-backport-check.py'))
AUDIT=importlib.util.module_from_spec(SPEC); SPEC.loader.exec_module(AUDIT)

class ProvenanceTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.root=pathlib.Path(self.tmp.name)
        (self.root/'source').mkdir(); (self.root/'source/Package.swift').write_text('// swift-tools-version: 6.1\n')
        self.revision='a'*40
        with tarfile.open(self.root/'source.tar.gz','w:gz',format=tarfile.PAX_FORMAT,pax_headers={'comment':self.revision}) as tf:
            data=(self.root/'source/Package.swift').read_bytes(); info=tarfile.TarInfo('repo-'+self.revision+'/Package.swift');info.size=len(data); tf.addfile(info,io.BytesIO(data))
        _,files=AUDIT.archive_files(self.root/'source.tar.gz')
        (self.root/'files.json').write_text(json.dumps(files))
        self.pin={'identity':'fixture','archive':'source.tar.gz','source':'source','inventory':'files.json','revision':self.revision,'archive_sha256':AUDIT.sha(self.root/'source.tar.gz'),'inventory_sha256':AUDIT.sha(self.root/'files.json'),'symlinks':{}}
    def tearDown(self): self.tmp.cleanup()
    def test_exact_source(self): self.assertEqual(AUDIT.verify_package(self.pin,self.root),1)
    def test_source_mutation_rejected(self):
        (self.root/'source/Package.swift').write_text('// swift-tools-version: 5.9\n')
        with self.assertRaisesRegex(ValueError,'extracted source changed'): AUDIT.verify_package(self.pin,self.root)
    def test_extra_source_rejected(self):
        (self.root/'source/stub.swift').write_text('')
        with self.assertRaisesRegex(ValueError,'extracted source changed'): AUDIT.verify_package(self.pin,self.root)
    def test_archive_tamper_rejected(self):
        with open(self.root/'source.tar.gz','ab') as f:f.write(b'tamper')
        with self.assertRaisesRegex(ValueError,'archive hash changed'): AUDIT.verify_package(self.pin,self.root)
    def test_commit_mismatch_rejected(self):
        self.pin['revision']='b'*40
        with self.assertRaisesRegex(ValueError,'archive commit changed'): AUDIT.verify_package(self.pin,self.root)
    def test_inventory_tamper_rejected(self):
        (self.root/'files.json').write_text('{}')
        with self.assertRaisesRegex(ValueError,'inventory changed'): AUDIT.verify_package(self.pin,self.root)
    def test_510_is_newer_than_59(self): self.assertGreater(AUDIT.tools_version('// swift-tools-version:5.10\n'),(5,9))
    def test_manifest_directive_required(self):
        with self.assertRaises(ValueError): AUDIT.tools_version('import PackageDescription')
    def test_manifest_gates(self):
        self.assertGreater(AUDIT.tools_version('// swift-tools-version:6.4\n'),(5,9))
        self.assertEqual(AUDIT.tools_version('// swift-tools-version: 5.9\n'),(5,9))
if __name__=='__main__': unittest.main(verbosity=2)
