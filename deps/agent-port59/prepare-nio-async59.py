#!/usr/bin/env python3
"""Prepare explicit Swift5.9 async compatibility source overlay, never upstream edits.
Modern isolation/region-transfer APIs stay byte-exact in compiler branches.
Swift5.9 retains the existing nonisolated async overloads and Sendable factory.
No attempt to emulate transferring a non-Sendable region on an older compiler.
"""
from pathlib import Path
import difflib,hashlib,json,re
import tree_sitter as ts
import tree_sitter_swift as swift
ROOT=Path(__file__).resolve().parents[2]
UP=ROOT/'deps/agent-swift59/nm'
OUT=Path(__file__).resolve().parent/'nio-async'
PARSER=ts.Parser(ts.Language(swift.language()))
FILES={'Sources/NIOCore/AsyncChannel/AsyncChannel.swift':('executeThenClose',2),
       'Sources/NIOCore/NIODecodedAsyncSequence.swift':('next',1),
       'Sources/NIOCore/NIOLoopBound.swift':('makeBoxSendingValue',1)}
def sha(b):return hashlib.sha256(b).hexdigest()
def nodes(n):
 yield n
 for c in n.children:yield from nodes(c)
def generate():
 rows=[];api=[];patch=[];OUT.mkdir(exist_ok=True)
 for rel,(name,count) in FILES.items():
  original=(UP/rel).read_bytes();data=original
  if rel.endswith('NIOLoopBound.swift'):
   data=(ROOT/'deps/agent-port59/nio-core/overlay'/rel).read_bytes()
  tree=PARSER.parse(data);edits=[]
  for node in nodes(tree.root_node):
   if node.type!='function_declaration':continue
   ident=next((c for c in node.children if c.type=='simple_identifier'),None)
   if not ident or data[ident.start_byte:ident.end_byte].decode()!=name:continue
   raw=data[node.start_byte:node.end_byte]
   if b'#isolation' not in raw and b'sending Value' not in raw:continue
   indent=b' '*node.start_point.column
   guarded=b'#if compiler(>=6.0)\n'+indent+raw+b'\n'+indent+b'#endif'
   edits.append((node.start_byte,node.end_byte,guarded))
   api.append({'file':rel,'name':name,'originalSHA256':sha(raw),'original':raw.decode(),'reason':'Explicit actor inheritance / region transfer has no equivalent in Swift5.9; old overload remains available.', 'modernImplementationUnchanged':True})
  assert len(edits)==count,(rel,len(edits))
  for a,b,new in sorted(edits,reverse=True):data=data[:a]+new+data[b:]
  dest=OUT/'overlay'/rel;dest.parent.mkdir(parents=True,exist_ok=True);dest.write_bytes(data)
  rows.append({'path':rel,'upstreamSHA256':sha(original),'overlaySHA256':sha(data),'containsPriorRethrowsPort':rel.endswith('NIOLoopBound.swift')})
  patch.extend(difflib.unified_diff(original.decode().splitlines(True),data.decode().splitlines(True),fromfile='a/'+rel,tofile='b/'+rel))
 rel='Sources/NIOCore/AsyncAwaitSupport.swift';original=(UP/rel).read_bytes();data=original
 # Both DEBUG CheckedContinuation and release UnsafeContinuation get a real
 # 5.9 implementation. Keep 6.0 and >=6.1 branches exactly as upstream.
 pattern=re.compile(rb'(#else\n)(@available\(macOS 10\.15, iOS 13, tvOS 13, watchOS 6, \*\)\n@inlinable\nfunc withNIOUnsafeThrowingContinuation<T: Sendable>\([\s\S]*?\n}\n)(#endif  // compiler 6\.0)')
 seen=[]
 def convert(match):
  raw=match[2]
  legacy=raw.replace(b'    isolation: isolated (any Actor)? = #isolation,\n',b'').replace(b'(isolation: isolation, fn)',b'(fn)')
  assert b'#isolation' not in legacy and b'isolation:' not in legacy
  seen.append({'file':rel,'name':'withNIOUnsafeThrowingContinuation','originalSHA256':sha(raw),'original':raw.decode(),'legacy':legacy.decode(),'legacySHA256':sha(legacy),'reason':'Existing T:Sendable bound and checked/unsafe mode preserved; use Swift5.9 continuation initializer without actor-isolation parameter.'})
  return b'#elseif compiler(>=6.0)\n'+raw+b'#else\n'+legacy+match[3]
 data,n=pattern.subn(convert,data);assert n==2,n
 dest=OUT/'overlay'/rel;dest.parent.mkdir(parents=True,exist_ok=True);dest.write_bytes(data)
 rows.append({'path':rel,'upstreamSHA256':sha(original),'overlaySHA256':sha(data),'containsPriorRethrowsPort':False});api+=seen
 patch.extend(difflib.unified_diff(original.decode().splitlines(True),data.decode().splitlines(True),fromfile='a/'+rel,tofile='b/'+rel))
 rawpatch=''.join(patch).encode();(OUT/'nio-async59.patch').write_bytes(rawpatch)
 report={'schemaVersion':1,'upstreamRevision':'cd6710454f25733900e133c6caf5188952763c36','files':rows,'apiChanges':api,'patchSHA256':sha(rawpatch),'sourcePortAppliedToProduction':False,'swift59SemanticCompilationVerified':False,'retainedLegacyAPIs':['NIOAsyncChannel.executeThenClose without isolation','NIODecodedAsyncSequence.Iterator.next()','NIOLoopBoundBox.makeBoxSendingValue where Value:Sendable'],'unsupportedLegacyCapability':'Region-transfer of non-Sendable values / explicit inherited actor isolation is not emulated or claimed available.'}
 (OUT/'port.json').write_text(json.dumps(report,indent=2)+'\n');print(json.dumps({'overlayFiles':len(rows),'guardedModernAPIs':4,'legacyContinuationFunctions':2,'productionApplied':False,'semanticCompilation':False}))
if __name__=='__main__':generate()
