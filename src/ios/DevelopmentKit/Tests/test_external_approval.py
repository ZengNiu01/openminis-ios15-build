"""Portable digest-contract model + source wiring; not execution of the Swift helper."""
from pathlib import Path
import hashlib,json,unittest,tempfile
R=Path(__file__).resolve().parents[4]
S=R/'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinBuild'
def binding(manifest,script):
 value={'format':'minis.external-build-approval.v1','manifest':manifest,'scriptSHA256':'sha256:'+hashlib.sha256(script).hexdigest(),'interpreter':manifest['external'].get('interpreter','sh'),'arguments':manifest['external'].get('arguments',[])}
 return hashlib.sha256(json.dumps(value,sort_keys=True,separators=(',',':')).encode()).hexdigest()
class ExternalApproval(unittest.TestCase):
 def setUp(self): self.m={'projectID':'p','kind':'workspace','external':{'script':'apelin/build.sh'}}
 def test_script_changes_digest(self): self.assertNotEqual(binding(self.m,b'exit 0'),binding(self.m,b'exit 1'))
 def test_interpreter_changes_digest(self):
  n=json.loads(json.dumps(self.m));n['external']['interpreter']='bash';self.assertNotEqual(binding(self.m,b'x'),binding(n,b'x'))
 def test_arguments_change_digest(self):
  n=json.loads(json.dumps(self.m));n['external']['arguments']=['--release'];self.assertNotEqual(binding(self.m,b'x'),binding(n,b'x'))
 def test_project_identity_changes_digest(self):
  n=dict(self.m,projectID='another');self.assertNotEqual(binding(self.m,b'x'),binding(n,b'x'))
 def test_canonical_member_order(self): self.assertEqual(binding(self.m,b'x'),binding(dict(reversed(list(self.m.items()))),b'x'))
 def test_swift_wire_paths(self):
  h=(S/'Pipeline/ExternalBuildApproval.swift').read_text();w=(S/'Worker/BuildWorker.swift').read_text()
  self.assertIn('CanonicalJSON.digest(binding)',h);self.assertIn('scriptSHA256',h)
  self.assertIn('ExternalBuildApproval.digests(manifest: manifest, root: root)',w)
  self.assertIn('ExternalBuildApproval.verify(request.approvedBuildDigest, root: root)',w)
if __name__=='__main__': unittest.main(verbosity=2)
