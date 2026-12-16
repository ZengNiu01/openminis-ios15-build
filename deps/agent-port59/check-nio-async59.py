#!/usr/bin/env python3
"""Verify exact-source async overlay and its real preprocessor branch structure.
This does not execute or substitute for the Swift semantic compiler.
"""
from pathlib import Path
import difflib,hashlib,importlib.util,json,subprocess,tempfile,unittest
import tree_sitter as ts
import tree_sitter_swift as swift
ROOT=Path(__file__).resolve().parents[2];BASE=Path(__file__).resolve().parent/'nio-async';UP=ROOT/'deps/agent-swift59/nm'
def sha(b):return hashlib.sha256(b).hexdigest()
P=ts.Parser(ts.Language(swift.language()))
def walk(n):
 yield n
 for c in n.children:yield from walk(c)
def legacy_branch(data, debug=False):
 # Select only the explicit compiler/DEBUG/Dispatch conditions used by these
 # four files. Unknown conditions fail rather than guessing source reachability.
 stack=[];enabled=True;out=[]
 for line in data.decode().splitlines(True):
  text=line.strip()
  if text.startswith(('#if ', '#elseif ')):
   expr=text.split(' ',1)[1]
   if expr=='DEBUG':condition=debug
   elif expr=='canImport(Dispatch)':condition=True
   elif expr.startswith('compiler(>=6.'):condition=False
   else:raise AssertionError('unknown condition '+expr)
   if text.startswith('#if '):stack.append([enabled,condition]);enabled=enabled and condition
   else:
    parent,seen=stack[-1];enabled=parent and not seen and condition;stack[-1][1]=seen or condition
  elif text=='#else':
   parent,seen=stack[-1];enabled=parent and not seen;stack[-1][1]=True
  elif text.startswith('#endif'):
   enabled=stack.pop()[0]
  elif enabled:out.append(line)
 assert not stack
 return ''.join(out).encode()

def check(report=None):
 d=report or json.loads((BASE/'port.json').read_text())
 assert d['upstreamRevision']=='cd6710454f25733900e133c6caf5188952763c36'
 assert sha((BASE/'nio-async59.patch').read_bytes())==d['patchSHA256']
 for row in d['files']:
  src=(UP/row['path']).read_bytes();dst=(BASE/'overlay'/row['path']).read_bytes()
  assert sha(src)==row['upstreamSHA256'];assert sha(dst)==row['overlaySHA256']
  for debug in (False,True):
   legacy=legacy_branch(dst,debug);tree=P.parse(legacy)
   errors=[n for n in walk(tree.root_node) if n.type=='ERROR' or n.is_missing]
   assert not errors,(row['path'],debug,[(n.start_point,n.type) for n in errors])
   assert b'#isolation' not in legacy and b': sending ' not in legacy and b'-> sending ' not in legacy
 for api in d['apiChanges']:
  b=(BASE/'overlay'/api['file']).read_bytes()
  assert sha(api['original'].encode())==api['originalSHA256']
  assert api['original'].encode() in b,'modern implementation changed'
  if 'legacy' in api:
   legacy=api['legacy'];assert sha(legacy.encode())==api['legacySHA256'];assert legacy.encode() in b
   assert 'T: Sendable' in legacy and '#isolation' not in legacy and 'isolation:' not in legacy
   assert 'try await withCheckedThrowingContinuation(fn)' in legacy or 'try await withUnsafeThrowingContinuation(fn)' in legacy
 # Replay the real patch against full exact original files, including the
 # earlier NIOLoopBound typed-throws port. No fuzz or patch-context guesses.
 with tempfile.TemporaryDirectory(prefix='nap-') as t:
  root=Path(t)
  for row in d['files']:
   p=root/row['path'];p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes((UP/row['path']).read_bytes())
  r=subprocess.run(['patch','-p1','--fuzz=0','--batch','-i',str(BASE/'nio-async59.patch')],cwd=root,capture_output=True)
  assert r.returncode==0,r.stderr.decode()
  for row in d['files']:assert (root/row['path']).read_bytes()==(BASE/'overlay'/row['path']).read_bytes()
 assert d['sourcePortAppliedToProduction'] is False and d['swift59SemanticCompilationVerified'] is False
 return {'files':len(d['files']),'apiChanges':len(d['apiChanges']),'treeSitterErrors':0,'patchReplay':'exact-fuzz-0','semanticCompilationExecuted':False}
class PortTests(unittest.TestCase):
 def test_exact_full_overlay_and_patch(self):check()
 def test_hash_tamper_rejected(self):
  d=json.loads((BASE/'port.json').read_text());d['files'][0]['overlaySHA256']='0'*64
  with self.assertRaises(AssertionError):check(d)
 def test_modern_implementation_and_sendable_contract(self):
  d=json.loads((BASE/'port.json').read_text());d['apiChanges'][-1]['legacy']=d['apiChanges'][-1]['legacy'].replace('T: Sendable','T')
  with self.assertRaises(AssertionError):check(d)
if __name__=='__main__':
 unittest.main(exit=False);print(json.dumps(check(),indent=2))
