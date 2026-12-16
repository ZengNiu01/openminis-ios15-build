#!/usr/bin/env python3
"""Offline structural acceptance. Not a Swift compiler or compatibility claim."""
import hashlib, json, re, shutil, subprocess, tempfile, unittest
from pathlib import Path
import tree_sitter as ts
import tree_sitter_swift as swift
BASE = Path(__file__).resolve().parent
ROOT = BASE.parents[2]
SRC = ROOT / 'deps/agent-swift59/nm'
def sha(data): return hashlib.sha256(data).hexdigest()
def require_hash(data, expected):
 if sha(data) != expected: raise ValueError('SHA256 mismatch')
def walk(node):
 yield node
 for c in node.children: yield from walk(c)
def parse_function(data):
 tree=ts.Parser(ts.Language(swift.language())).parse(data)
 errors=[(n.type,list(n.start_point)) for n in walk(tree.root_node) if n.type=='ERROR' or n.is_missing]
 if errors: raise ValueError(str(errors))
 return next(n for n in walk(tree.root_node) if n.type=='function_declaration')
def body(data):
 n=parse_function(data)
 return next(data[c.start_byte:c.end_byte] for c in n.children if c.type=='function_body')
def verify():
 p=json.loads((BASE/'port.json').read_text())
 require_hash((BASE/'nio-core-swift59.patch').read_bytes(),p['patch_sha256'])
 # Bind to the immutable catalog, not merely the overlay's own expected hashes.
 catalog=json.loads((ROOT/'deps/agent-swift59/catalog.json').read_text())
 upstream=next(x for x in catalog['packages'] if x['source']=='deps/agent-swift59/nm')
 assert upstream==p['upstream']
 require_hash((ROOT/upstream['archive']).read_bytes(),upstream['archive_sha256'])
 inv=ROOT/upstream['inventory']; require_hash(inv.read_bytes(),upstream['inventory_sha256'])
 inventory=json.loads(inv.read_text())
 for name,expected in inventory.items(): require_hash((SRC/name).read_bytes(),expected)
 for file in p['files']:
  assert inventory[file['path']]==file['upstream_sha256']
  original=(SRC/file['path']).read_bytes(); overlay=(BASE/'overlay'/file['path']).read_bytes()
  require_hash(original,file['upstream_sha256']); require_hash(overlay,file['overlay_sha256'])
  # Removing exactly the reviewed wrappers restores every upstream byte.
  for api in (a for a in p['apis'] if a['file']==file['path']):
   old=api['original'].encode(); legacy=api['legacy'].encode()
   require_hash(old,api['original_sha256']); require_hash(legacy,api['legacy_sha256'])
   parse_function(legacy)
   old_body=re.sub(rb'throws\((ErrorType|Failure)\)',b'throws',body(old))
   assert old_body==body(legacy), api['name']
   assert re.search(rb'\) rethrows(?: ->| \{)',legacy), api['name']
   indent=b' '*4
   wrapper=b'#if compiler(>=6.0) && !NIO_SWIFT59_RETHROWS\n'+indent+old+b'\n'+indent+b'#else\n'+indent+legacy+b'\n'+indent+b'#endif'
   assert overlay.count(wrapper)==1, api['name']
   overlay=overlay.replace(wrapper,old,1)
  assert overlay==original, file['path']
 with tempfile.TemporaryDirectory(prefix='nio59-patch-') as temp:
  temp=Path(temp)
  for f in p['files']:
   dest=temp/f['path']; dest.parent.mkdir(parents=True,exist_ok=True); shutil.copyfile(SRC/f['path'],dest)
  replay=subprocess.run(['patch','-p1','--batch','--fuzz=0','-i',str(BASE/'nio-core-swift59.patch')],cwd=temp,text=True,capture_output=True)
  assert replay.returncode==0, replay.stdout+replay.stderr
  for f in p['files']: require_hash((temp/f['path']).read_bytes(),f['overlay_sha256'])
 fixture=(BASE/'tests/NIOPort59RethrowsTests.swift').read_bytes()
 tree=ts.Parser(ts.Language(swift.language())).parse(fixture)
 assert not tree.root_node.has_error, 'test fixture tree-sitter syntax errors'
 # Function names, not line hits: all reviewed overload families have fixture calls.
 assert all(api['name'].encode() in fixture for api in p['apis'])
 print(json.dumps({'upstream_version':p['upstream']['version'],'revision':p['upstream']['revision'],
  'api_count':len(p['apis']),'overlay_files':len(p['files']),'patch_replay':'pass_fuzz_0',
  'original_roundtrip':'exact','legacy_function_tree_sitter':'pass_19',
  'test_fixture_tree_sitter':'pass','body_statement_preservation':'pass_19',
  'swiftc_on_path':shutil.which('swiftc'),'semantic_compilation_executed':False,
  'swift59_compatible_verified':False,'result':'local_source_increment_structurally_verified'},indent=2))
class IntegrityTests(unittest.TestCase):
 def test_byte_mutation_rejected(self):
  with self.assertRaises(ValueError): require_hash(b'mutated',sha(b'original'))
 def test_patch_mutation_rejected(self):
  data=(BASE/'nio-core-swift59.patch').read_bytes()
  with self.assertRaises(ValueError): require_hash(data+b'\n',sha(data))
 def test_body_mutation_detected(self):
  a=b'public func f(_ body: () throws -> Int) rethrows -> Int { try body() }'
  b=a.replace(b'try body()',b'0')
  self.assertNotEqual(body(a),body(b))
 def test_full_overlay(self): verify()
if __name__=='__main__': unittest.main(verbosity=2)
