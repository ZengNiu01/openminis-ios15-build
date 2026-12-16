"""Source-port acceptance; no claims of Swift typechecking or device execution."""
from pathlib import Path
import copy,hashlib,importlib.util,json,subprocess,tempfile,unittest
import tree_sitter as ts
import tree_sitter_swift as swift
ROOT=Path(__file__).resolve().parents[2];BASE=ROOT/'deps/agent-port59';UP=ROOT/'deps/agent-swift59/nm'
def load(path,name):
 s=importlib.util.spec_from_file_location(name,path);m=importlib.util.module_from_spec(s);s.loader.exec_module(m);return m
A=load(BASE/'check-nio-async59.py','async_port_acceptance');C=load(BASE/'assemble-nio59.py','nio_assembly')
def legacy_posix(data):
 stack=[];enabled=True;out=[]
 for line in data.decode().splitlines(True):
  t=line.strip()
  if t.startswith(('#if ','#elseif ')):
   expr=t.split(' ',1)[1]
   if expr in ('!os(WASI)','canImport(Dispatch)'):value=True
   elif expr.startswith('compiler(>='):value=False
   else:raise AssertionError('unreviewed condition '+expr)
   if t.startswith('#if '):stack.append([enabled,value]);enabled=enabled and value
   else:
    parent,seen=stack[-1];enabled=parent and not seen and value;stack[-1][1]=seen or value
  elif t=='#else':parent,seen=stack[-1];enabled=parent and not seen;stack[-1][1]=True
  elif t.startswith('#endif'):enabled=stack.pop()[0]
  elif enabled:out.append(line)
 assert not stack
 return ''.join(out).encode()
class NIOPortTests(unittest.TestCase):
 def test_async_overlay_exact_source_and_zero_fuzz_replay(self):
  self.assertEqual(A.check()['apiChanges'],6)
 def test_posix_legacy_bodies_preserve_cleanup_and_error_flow(self):
  d=json.loads((BASE/'nio-posix/port.json').read_text())
  for row in d['apis']:
   b=(BASE/'nio-posix/overlay'/row['file']).read_text();self.assertIn(row['original'],b);self.assertIn(row['legacy'],b)
   old=row['original'][row['original'].index('{'):];new=row['legacy'][row['legacy'].index('{'):]
   self.assertEqual(old,new);self.assertEqual(hashlib.sha256(old.encode()).hexdigest(),row['bodySHA256'])
  finalizer=next(r for r in d['apis'] if r['name']=='asyncDo')['legacy']
  self.assertIn('finally: @Sendable @escaping',finalizer);self.assertEqual(finalizer.count('try await Task {'),2)
  self.assertIn('throw error',finalizer)
 def test_posix_embedded_legacy_branches_have_no_new_isolation_syntax(self):
  d=json.loads((BASE/'nio-posix/port.json').read_text());parser=ts.Parser(ts.Language(swift.language()))
  for row in d['files']:
   p=BASE/'nio-posix/overlay'/row['path'];raw=p.read_bytes()
   self.assertEqual(hashlib.sha256(raw).hexdigest(),row['overlaySHA256']);legacy=legacy_posix(raw)
   self.assertNotIn(b'#isolation',legacy);self.assertNotIn(b'nonisolated(unsafe)',legacy);self.assertNotIn(b' sending ',legacy)
   # The grammar reports missing nodes for upstream empty-tuple expressions
   # in MultiThreadedEventLoopGroup. Compare raw diagnostics with upstream;
   # separately parse each actual new legacy function without ignoring errors.
   def findings(data):
    todo=[parser.parse(data).root_node];result=[]
    while todo:
     node=todo.pop();todo.extend(node.children)
     if node.type=='ERROR' or node.is_missing:result.append((node.type,node.is_missing,data[node.start_byte:node.end_byte]))
    return sorted(result)
   self.assertEqual(findings(legacy),findings((UP/row['path']).read_bytes()) if p.name=='MultiThreadedEventLoopGroup.swift' else [],row['path'])
   if p.name=='AsyncTestingChannel.swift':self.assertIn(b'@usableFromInline\n    var channelcore:',legacy)
 def test_posix_patch_replays_exactly(self):
  d=json.loads((BASE/'nio-posix/port.json').read_text())
  self.assertEqual(hashlib.sha256((BASE/'nio-posix/nio-posix59.patch').read_bytes()).hexdigest(),d['patchSHA256'])
  with tempfile.TemporaryDirectory(prefix='np-') as t:
   root=Path(t)
   for row in d['files']:
    p=root/row['path'];p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes((UP/row['path']).read_bytes())
   result=subprocess.run(['patch','-p1','--fuzz=0','--batch','-i',str(BASE/'nio-posix/nio-posix59.patch')],cwd=root,capture_output=True)
   self.assertEqual(result.returncode,0,result.stderr)
   for row in d['files']:self.assertEqual((root/row['path']).read_bytes(),(BASE/'nio-posix/overlay'/row['path']).read_bytes())
 def test_complete_assembly_is_local_fixed_and_keeps_prior_port(self):
  with tempfile.TemporaryDirectory(prefix='na-') as t:
   out=Path(t)/'candidate';d=C.assemble(out)
   self.assertTrue(d['sourceAssemblyComplete']);self.assertFalse(d['swift59SemanticCompilationVerified']);self.assertFalse(d['agentIntegrationApplied'])
   manifest=(out/'swift-nio/Package.swift').read_text()
   self.assertTrue(manifest.startswith('// swift-tools-version:5.9'))
   self.assertNotIn('.package(url:',manifest);self.assertEqual(manifest.count('.package(path:'),3)
   self.assertEqual(d['overlaidFiles'],11)
   self.assertEqual({r['identity']:r['version'] for r in d['dependencies']},{'swift-atomics':'1.2.0','swift-collections':'1.1.4','swift-system':'1.4.0'})
   self.assertIn('NIO_SWIFT59_RETHROWS',(out/'swift-nio/Sources/NIOCore/NIOLoopBound.swift').read_text())
   self.assertTrue((out/'swift-nio/LICENSE.txt').is_file())
   with self.assertRaisesRegex(ValueError,'fresh'):C.assemble(out)
if __name__=='__main__':unittest.main()
