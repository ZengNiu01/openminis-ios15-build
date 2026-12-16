#!/usr/bin/env python3
"""Explicit NIOPosix/Embedded Swift5.9 overlay. Original source remains immutable.
Candidate only: compiler/typechecking and concurrent behavior are not verified.
"""
from pathlib import Path
import difflib,hashlib,json
import tree_sitter as ts
import tree_sitter_swift as swift
ROOT=Path(__file__).resolve().parents[2];UP=ROOT/'deps/agent-swift59/nm';OUT=Path(__file__).resolve().parent/'nio-posix'
P=ts.Parser(ts.Language(swift.language()))
def sha(b):return hashlib.sha256(b).hexdigest()
def walk(n):
 yield n
 for child in n.children:yield from walk(child)
def generate():
 rows=[];apis=[];patch=[];OUT.mkdir(exist_ok=True)
 plans={'Sources/NIOPosix/StructuredConcurrencyHelpers.swift':('asyncDo',b'    isolation: isolated (any Actor)? = #isolation,\n'),
 'Sources/NIOPosix/MultiThreadedEventLoopGroup.swift':('withEventLoopGroup',b'        isolation actor: isolated (any Actor)? = #isolation,\n')}
 for rel,(name,isolation) in plans.items():
  src=(UP/rel).read_bytes();tree=P.parse(src);matches=[]
  for node in walk(tree.root_node):
   if node.type!='function_declaration':continue
   ident=next((c for c in node.children if c.type=='simple_identifier'),None)
   if ident and src[ident.start_byte:ident.end_byte].decode()==name:matches.append(node)
  assert len(matches)==1,(rel,len(matches));n=matches[0];original=src[n.start_byte:n.end_byte]
  assert original.count(isolation)==1
  legacy=original.replace(isolation,b'').replace(b'-> sending R',b'-> R').replace(b'finally: sending @escaping',b'finally: @Sendable @escaping')
  assert b'#isolation' not in legacy and b' sending ' not in legacy
  # Keep asyncDo's actual body/error/uncancelled cleanup tasks and the group's
  # creation, shutdown override, callback and errors exactly as upstream.
  origbody=original[original.index(b'{'):];legacybody=legacy[legacy.index(b'{'):];assert origbody==legacybody
  indent=b' '*n.start_point.column
  replacement=b'#if compiler(>=6.0)\n'+indent+original+b'\n'+indent+b'#else\n'+indent+legacy+b'\n'+indent+b'#endif'
  dst=src[:n.start_byte]+replacement+src[n.end_byte:]
  dest=OUT/'overlay'/rel;dest.parent.mkdir(parents=True,exist_ok=True);dest.write_bytes(dst)
  rows.append({'path':rel,'originalSHA256':sha(src),'overlaySHA256':sha(dst)})
  apis.append({'file':rel,'name':name,'original':original.decode(),'legacy':legacy.decode(),'originalSHA256':sha(original),'legacySHA256':sha(legacy),'bodySHA256':sha(origbody),'legacyContract':'No inherited actor context / region transfer on5.9; finalizer explicitly Sendable; existing cleanup order/error propagation preserved. Full Swift5 concurrency checking is pending.'})
  patch.extend(difflib.unified_diff(src.decode().splitlines(True),dst.decode().splitlines(True),fromfile='a/'+rel,tofile='b/'+rel))
 rel='Sources/NIOEmbedded/AsyncTestingChannel.swift';src=(UP/rel).read_bytes();dst=src
 for line in (b'    nonisolated(unsafe) var channelcore: EmbeddedChannelCore!',b'    nonisolated(unsafe) private var _pipeline: ChannelPipeline!'):
  assert dst.count(line)==1
  declaration=(b'    @usableFromInline\n'+line) if b'var channelcore:' in line else line
  legacy=declaration.replace(b'nonisolated(unsafe) ',b'');replacement=b'    #if compiler(>=5.10)\n'+declaration+b'\n    #else\n'+legacy+b'\n    #endif'
  assert dst.count(declaration)==1
  dst=dst.replace(declaration,replacement)
 dest=OUT/'overlay'/rel;dest.parent.mkdir(parents=True,exist_ok=True);dest.write_bytes(dst)
 rows.append({'path':rel,'originalSHA256':sha(src),'overlaySHA256':sha(dst)})
 patch.extend(difflib.unified_diff(src.decode().splitlines(True),dst.decode().splitlines(True),fromfile='a/'+rel,tofile='b/'+rel))
 raw=''.join(patch).encode();(OUT/'nio-posix59.patch').write_bytes(raw)
 report={'schemaVersion':1,'revision':'cd6710454f25733900e133c6caf5188952763c36','files':rows,'apis':apis,'patchSHA256':sha(raw),'embeddedStorage':'Same two stored properties, initializer, event-loop dispatch/preconditions; only compiler-specific unsafe isolation annotation guarded. Not a new synchronization primitive.','productionApplied':False,'semanticCompilationVerified':False}
 (OUT/'port.json').write_text(json.dumps(report,indent=2)+'\n');print(json.dumps({'files':len(rows),'asyncAPIs':len(apis),'embeddedProperties':2,'semanticCompilationVerified':False}))
if __name__=='__main__':generate()
