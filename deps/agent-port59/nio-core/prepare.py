#!/usr/bin/env python3
"""Generate a reviewed NIOCore overlay. Never writes to upstream trees."""
import difflib, hashlib, json, re
from pathlib import Path
import tree_sitter as ts
import tree_sitter_swift as swift
ROOT = Path(__file__).resolve().parents[3]
OUT = Path(__file__).resolve().parent
SRC = ROOT / 'deps/agent-swift59/nm'
# Explicit review scope, not a global syntax rewrite. Span APIs are left unchanged.
PLAN = {
 'ByteBuffer-core.swift': {
  'withUnsafeMutableReadableBytes': 'Direct body call after CoW; no index updates.',
  'withUnsafeMutableWritableBytes': 'Direct body call after CoW; writer index unchanged.',
  'writeWithUnsafeMutableBytes': 'Two overloads; delegated callback throws before writer index commit.',
  'withVeryUnsafeBytes': 'Direct callback on full sliced storage; no ownership changes.',
  'withVeryUnsafeMutableBytes': 'CoW before callback, including failure; no rollback added.',
  'withUnsafeReadableBytes': 'Direct callback on readable slice; indices unchanged.',
  'withUnsafeReadableBytesWithStorageManagement': 'Unmanaged passUnretained lifetime contract unchanged.',
  'withVeryUnsafeBytesWithStorageManagement': 'Full storage plus passUnretained; no retain/release added.',
  'withVeryUnsafeMutableBytesWithStorageManagement': 'SPI and CoW retained; unmanaged contract unchanged.',
  'modifyIfUniquelyOwned': 'Callback skipped and nil returned if storage shared; otherwise direct inout call.'},
 'ByteBuffer-aux.swift': {
  'readWithUnsafeReadableBytes': 'Two overloads; reader index commit occurs only after callback returns.',
  'readWithUnsafeMutableReadableBytes': 'Two overloads; CoW/memory mutations persist on error, index commit skipped.'},
 'ByteBuffer-views.swift': {
  'withUnsafeBytes': 'Same view offset/count and buffer delegation, unchanged pointer lifetime.',
  'withContiguousStorageIfAvailable': 'Delegates through view withUnsafeBytes; returns callback value wrapped in Optional.'},
 'ByteBuffer-binaryEncodedLengthPrefix.swift': {
  'writeLengthPrefixed': 'Same do/catch writer-index rollback, rethrow original error; length strategy is nonthrowing.'},
 'NIOLoopBound.swift': {
  'withValue': 'EventLoop precondition before handler; inout writes persist even when handler throws.'}
}
EXPECTED = {'ByteBuffer-core.swift': 11, 'ByteBuffer-aux.swift': 4, 'ByteBuffer-views.swift': 2,
            'ByteBuffer-binaryEncodedLengthPrefix.swift': 1, 'NIOLoopBound.swift': 1}
def sha(b): return hashlib.sha256(b).hexdigest()
def nodes(n):
 yield n
 for child in n.children: yield from nodes(child)
def generate():
 parser = ts.Parser(ts.Language(swift.language()))
 apis, files, patch = [], [], []
 for filename, names in PLAN.items():
  rel = 'Sources/NIOCore/' + filename
  data = (SRC / rel).read_bytes()
  tree = parser.parse(data)
  edits = []
  for node in nodes(tree.root_node):
   if node.type != 'function_declaration': continue
   ident = next((c for c in node.children if c.type == 'simple_identifier'), None)
   name = data[ident.start_byte:ident.end_byte].decode() if ident else ''
   original = data[node.start_byte:node.end_byte]
   if name not in names or b'throws(' not in original: continue
   error = 'Failure' if name == 'withValue' else 'ErrorType'
   # The reviewed API only permits propagation of its one callback's error.
   # Change that declaration's generic list, callback type, result throws clause,
   # and explicitly annotated forwarding closures; preserve all executable statements.
   result_clause = next(c for c in node.children if c.type == 'throws_clause')
   body = next(c for c in node.children if c.type == 'function_body')
   generic = next(c for c in node.children if c.type == 'type_parameters')
   signature = data[node.start_byte:body.start_byte]
   expected_generic = data[generic.start_byte:generic.end_byte].decode()
   assert expected_generic.count(error + ': Error') == 1
   new_generic = expected_generic.replace(', ' + error + ': Error', '').replace(error + ': Error', '')
   if new_generic == '<>': new_generic = ''
   local = [
    (generic.start_byte-node.start_byte, generic.end_byte-node.start_byte, new_generic.encode()),
    (result_clause.start_byte-node.start_byte, result_clause.end_byte-node.start_byte, b'rethrows')]
   for match in re.finditer(rb'throws\(' + error.encode() + rb'\)', original):
    start, end = match.span()
    if start == result_clause.start_byte-node.start_byte: continue
    local.append((start, end, b'throws'))
   legacy = original
   for start,end,new in sorted(local, reverse=True): legacy=legacy[:start]+new+legacy[end:]
   assert error.encode() not in legacy
   # Explicit closure annotations become ordinary throws. All operations, catch,
   # preconditions, CoW, and reader/writer index statements stay in their order.
   indent = b' ' * node.start_point.column
   replacement = b'#if compiler(>=6.0) && !NIO_SWIFT59_RETHROWS\n'+indent+original+b'\n'+indent+b'#else\n'+indent+legacy+b'\n'+indent+b'#endif'
   edits.append((node.start_byte,node.end_byte,replacement))
   apis.append({'file':rel,'name':name,'line':node.start_point.row+1,
    'original_sha256':sha(original),'legacy_sha256':sha(legacy),
    'original':original.decode(),'legacy':legacy.decode(), 'review':names[name],
    'semantic_compilation_verified':False})
  assert len(edits)==EXPECTED[filename], (filename,len(edits))
  output=data
  for start,end,new in sorted(edits,reverse=True): output=output[:start]+new+output[end:]
  dest=OUT/'overlay'/rel; dest.parent.mkdir(parents=True,exist_ok=True); dest.write_bytes(output)
  files.append({'path':rel,'upstream_sha256':sha(data),'overlay_sha256':sha(output)})
  patch.extend(difflib.unified_diff(data.decode().splitlines(True),output.decode().splitlines(True),fromfile='a/'+rel,tofile='b/'+rel))
 patch_bytes=''.join(patch).encode(); (OUT/'nio-core-swift59.patch').write_bytes(patch_bytes)
 catalog=json.loads((ROOT/'deps/agent-swift59/catalog.json').read_text())
 upstream=next(p for p in catalog['packages'] if p['source']=='deps/agent-swift59/nm')
 report={'schema':1,'upstream':upstream,'patch_sha256':sha(patch_bytes),'files':files,'apis':apis,
  'api_count':len(apis),'modern_branch_original_retained':True,'swift59_semantic_compilation_verified':False}
 (OUT/'port.json').write_text(json.dumps(report,indent=2)+'\n')
 print(json.dumps({'apis':len(apis),'files':len(files),'patch_sha256':sha(patch_bytes),'semantic_compilation':False}))
if __name__=='__main__': generate()
