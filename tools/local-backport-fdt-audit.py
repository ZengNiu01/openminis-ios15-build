#!/usr/bin/env python3
"""Source audit only. No Swift compiler or Apple SDK typecheck is simulated."""
from pathlib import Path
import argparse,hashlib,json,re,importlib.util,shutil,sys
ROOT=Path(__file__).resolve().parents[1]
s=importlib.util.spec_from_file_location('transform',ROOT/'tools/local-backport-fdt-transform.py');m=importlib.util.module_from_spec(s);s.loader.exec_module(m)
def audit(root):
 findings=[];files=[]
 for name in m.PACKAGES:
  package=root/'DevKit/Apelin/Packages'/name
  manifest=(package/'Package.swift').read_text()
  if not re.match(r'// swift-tools-version:\s*5\.9\b',manifest): findings.append(name+': tools version is not 5.9')
  if 'swiftLanguageModes:' in manifest: findings.append(name+': Swift 6 manifest API')
  resolved=json.loads((package/'Package.resolved').read_text())
  if resolved.get('version')!=2: findings.append(name+': unsupported lock version')
  files+=list(package.rglob('*.swift'))
 for name in ('icli','libarchive.xcframework','swift-argument-parser'):
  package=root/'deps/local-swift59'/name
  files+=[package/'Package.swift']+list((package/'Sources').rglob('*.swift'))+list((package/'Tests').rglob('*.swift'))
 parser_errors=[];commas=[];modern=[]
 for f in sorted(set(files)):
  data=f.read_bytes();_,count=m.strip_call_commas(data)
  if count:commas.append({'path':str(f.relative_to(root)),'count':count})
  tree=m.PARSER.parse(data)
  for n in m.nodes(tree.root_node):
   if n.type=='ERROR' or n.is_missing:parser_errors.append({'path':str(f.relative_to(root)),'line':n.start_point.row+1,'kind':n.type,'missing':n.is_missing,'text':m.text(data,n)[:90]})
   if n.type=='macro_invocation' and re.match(r'#(?:expect|require)\b',m.text(data,n)):modern.append(str(f.relative_to(root)))
   if n.type=='modifiers' and 'nonisolated(unsafe)' in m.text(data,n):modern.append(str(f.relative_to(root)))
 if commas:findings.append('trailing parenthesized commas remain')
 if modern:findings.append('Swift Testing / Swift 5.10 isolation syntax remains')
 # These are real remaining blockers, not passed because source was fetched.
 wrapper=(root/'deps/local-swift59/libarchive.xcframework/Package.swift').read_text()
 blockers=[]
 if '.binaryTarget(' in wrapper:blockers.append('ArchiveKit still requires a binaryTarget; native source-to-iPhone build/link edge is NOT closed')
 for name in ('ApelinFormats','ApelinToolchain','ApelinDiagnostics'):
  package=root/'DevKit/Apelin/Packages'/name;manifest=(package/'Package.swift').read_text()
  for resource in re.findall(r'\.copy\("([^\"]+)"\)',manifest):
   if not any((d/resource).exists() for d in (package/'Tests').iterdir() if d.is_dir()):blockers.append(name+': missing declared test resource '+resource)
 return {'kind':'source audit, not Swift compilation','swiftc':shutil.which('swiftc'),'swift_compilation_executed':False,'swift_typecheck_verified':False,'files':len(set(files)),'source_findings':findings,'parser_errors':parser_errors,'unremoved_commas':commas,'modern_syntax':modern,'open_edges':blockers,'source_only_closure_verified':False}
def main():
 ap=argparse.ArgumentParser(description=__doc__);ap.add_argument('--root',type=Path,default=ROOT);ap.add_argument('--json',type=Path);ap.add_argument('--require-source-closure',action='store_true');args=ap.parse_args();r=audit(args.root)
 if args.json:args.json.write_text(json.dumps(r,indent=2)+'\n')
 print(json.dumps({k:v for k,v in r.items() if k not in ('parser_errors',)},indent=2));print('raw_tree_sitter_errors='+str(len(r['parser_errors'])))
 return 2 if r['source_findings'] or (args.require_source_closure and r['open_edges']) else 0
if __name__=='__main__':sys.exit(main())
