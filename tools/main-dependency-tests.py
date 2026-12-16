#!/usr/bin/env python3
"""Regression tests for reviewed candidate, not a Swift/iOS compilation test."""
import copy,importlib.util,json,os,pathlib,sys,tempfile,unittest
from unittest import mock
sys.dont_write_bytecode=True
ROOT=pathlib.Path(__file__).resolve().parents[1]
s=importlib.util.spec_from_file_location('check',ROOT/'tools/main-dependency-check.py');c=importlib.util.module_from_spec(s);s.loader.exec_module(c)
BASE=ROOT/'deps/main-swift'
class DependencyReviewTests(unittest.TestCase):
 @classmethod
 def setUpClass(cls):
  cls.report=json.loads((BASE/'catalog.json').read_text());cls.lock=json.loads((BASE/'Package.resolved.candidate.json').read_text())
 def test_link_bytes_preserves_target(self):
  with tempfile.TemporaryDirectory() as d:
   p=pathlib.Path(d)/'link';target=b'missing-\xff\n';os.symlink(target,os.fsencode(p))
   self.assertEqual(c.link_bytes(p),target)
   self.assertNotEqual(c.sha(c.link_bytes(p)),c.sha(target+b'tamper'))
 def test_walk_never_follows_links(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);(root/'real').mkdir();(root/'real/file').write_bytes(b'payload')
   (root/'alias').symlink_to('real',target_is_directory=True);(root/'broken').symlink_to('missing')
   # Path.is_file/is_dir follow links; forbid them throughout enumeration.
   with mock.patch.object(pathlib.Path,'is_file',side_effect=AssertionError('followed file')),mock.patch.object(pathlib.Path,'is_dir',side_effect=AssertionError('followed directory')):
    actual={p.relative_to(root).as_posix() for p in c.source_files(root)}
   self.assertEqual(actual,{'real/file','alias','broken'})
   self.assertEqual(c.link_bytes(root/'alias'),b'real');self.assertEqual(c.link_bytes(root/'broken'),b'missing')
 def test_all_literal_edges(self):self.assertEqual(c.verify_pins(self.report,self.lock),25)
 def test_full_export_integrity(self):self.assertEqual(c.verify(BASE)['exportedFiles'],6233)
 def test_duplicate_pin_rejected(self):
  lock=copy.deepcopy(self.lock);lock['pins'].append(copy.deepcopy(lock['pins'][0]))
  with self.assertRaises(ValueError):c.verify_pins(self.report,lock)
 def test_revision_tamper_rejected(self):
  lock=copy.deepcopy(self.lock);lock['pins'][0]['state']['revision']='0'*40
  with self.assertRaises(ValueError):c.verify_pins(self.report,lock)
 def test_unfetched_edge_rejected(self):
  r=copy.deepcopy(self.report);r['manifestEdges'].append({'kind':'remote','identity':'missing','requirement':{'from':'1.0.0'},'source':'test'})
  with self.assertRaises(ValueError):c.verify_pins(r,self.lock)
 def test_exact_requirement(self):self.assertTrue(c.satisfies('2.2.0','exact','2.2.0'));self.assertFalse(c.satisfies('2.2.1','exact','2.2.0'))
 def test_range_upper_bound_excluded(self):self.assertTrue(c.satisfies('0.9.0','from','0.4.0'));self.assertFalse(c.satisfies('1.0.0','from','0.4.0'))
 def test_symbolkit_minor_bound(self):self.assertTrue(c.satisfies('1.0.1','minor','1.0.1'));self.assertFalse(c.satisfies('1.1.0','minor','1.0.1'))
 def test_no_false_build_claim(self):
  for flag in ('sourceBuildReady','completeNativeClosure','semanticResolutionVerified','swiftTypecheckPerformed','iosBuildPerformed'):self.assertIs(self.report[flag],False)
 def test_vad_is_not_source_only_ready(self):
  p=next(p for p in self.report['packages'] if p['identity']=='realtimecutvadlibrary');self.assertTrue(any(r['kind']=='binaryTarget' for m in p['manifests'] for r in m['restrictions']));self.assertEqual(p['excludedFileCount'],0);self.assertFalse(self.report['completeNativeClosure'])
if __name__=='__main__':unittest.main(verbosity=2)
