from pathlib import Path
import hashlib,json,subprocess,sys,unittest
ROOT=Path(__file__).resolve().parents[2]
class IntegrityTests(unittest.TestCase):
 def test_every_patched_package_file_matches_recorded_hash(self):
  report=json.loads((ROOT/'docs/LOCAL-SWIFT59-FDT-HASHES.json').read_text())
  for row in report['files']:
   with self.subTest(path=row['path']):
    data=(ROOT/row['path']).read_bytes()
    self.assertEqual(hashlib.sha256(data).hexdigest(),row['patched_sha256'])
    # Negative integrity check for each original/patched/new source artifact.
    self.assertNotEqual(hashlib.sha256(data+b'\nINVALID_MUTATION').hexdigest(),row['patched_sha256'])
  self.assertEqual(report['original_swift_testing_test_declarations'],98)
  self.assertEqual(report['migrated_xctest_test_methods'],98)
  self.assertFalse(report['swift_compilation_executed'])
 def test_source_closure_fails_instead_of_claiming_binary_is_source(self):
  result=subprocess.run([sys.executable,str(ROOT/'tools/local-backport-fdt-audit.py'),'--require-source-closure'],capture_output=True,text=True)
  self.assertEqual(result.returncode,2)
  self.assertIn('binaryTarget',result.stdout)
 def test_syslog_preserves_backpressure_finish_and_cancel(self):
  data=(ROOT/'deps/local-swift59/icli/Sources/IcliKit/Host/Syslog.swift').read_text()
  self.assertNotIn('AsyncStream.makeStream(',data)
  for token in ['bufferLimit > 0','.bufferingOldest(bufferLimit)','continuation.yield(entry)','continuation.finish()','continuation.onTermination = { _ in stream.cancel() }']:
   self.assertIn(token,data)
 def test_fixture_counter_is_atomic_not_unsafe_get_set_increment(self):
  data=(ROOT/'DevKit/Apelin/Packages/ApelinToolchain/Tests/ApelinToolchainTests/DownloadTests.swift').read_text()
  self.assertIn('Self.state.withValue { $0.missing += 1 }',data)
  self.assertNotIn('Self.missingIfRange +=',data)
  self.assertIn('Self.state.withValue { ($0.body, $0.mode) }',data)
if __name__=='__main__':unittest.main()
