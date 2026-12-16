#!/usr/bin/env python3
"""Assemble exact original NIO + reviewed source overlays + fixed local deps.
Produces a real complete source tree, not a cache or success build report.
Requires Swift5.9.2 semantic verification before production use.
"""
from pathlib import Path
import argparse,hashlib,json,os,shutil,stat
ROOT=Path(__file__).resolve().parents[2];BASE=Path(__file__).resolve().parent

def sha(p):return hashlib.sha256(Path(p).read_bytes()).hexdigest()
def need(ok,msg):
 if not ok:raise ValueError(msg)
def copy_source(src,dest):
 pending=[src];files=[];links=[]
 while pending:
  with os.scandir(pending.pop()) as entries:
   for e in entries:
    p=Path(e.path)
    if e.name in ('.git','__pycache__','.build') or p.suffix=='.pyc':continue
    if e.is_symlink():links.append(p)
    elif e.is_dir(follow_symlinks=False):pending.append(p)
    elif e.is_file(follow_symlinks=False):files.append(p)
    else:raise ValueError('special source '+str(p))
 targets={p:os.readlink(os.fsencode(p)) for p in links}
 for p in files+links:
  q=dest/p.relative_to(src);q.parent.mkdir(parents=True,exist_ok=True)
  if p in targets:os.symlink(targets[p],os.fsencode(q))
  else:q.write_bytes(p.read_bytes());q.chmod(stat.S_IMODE(p.stat().st_mode));need(sha(q)==sha(p),'source copy mismatch')
 return len(files),len(links)
def assemble(output):
 output=Path(output).absolute();need(not output.exists(),'choose fresh output directory')
 need(not output.is_relative_to(ROOT) and not ROOT.is_relative_to(output),'output must be outside original project')
 # Verify every copied upstream byte against the already-reviewed inventory.
 catalog=json.loads((ROOT/'deps/agent-swift59/catalog.json').read_text())
 original=next(p for p in catalog['packages'] if p['identity']=='swift-nio-min')
 src=ROOT/original['source'];inventory=json.loads((ROOT/original['inventory']).read_text())
 for rel,digest in inventory.items():need(sha(src/rel)==digest,'original NIO differs '+rel)
 overlay_dirs=('nio-core','nio-async','nio-posix');overlays={};ports=[]
 for name in overlay_dirs:
  d=json.loads((BASE/name/'port.json').read_text());ports.append({'name':name,'manifestSHA256':sha(BASE/name/'port.json')})
  for row in d['files']:
   rel=row['path'];p=BASE/name/'overlay'/rel
   expected=row.get('overlay_sha256',row.get('overlaySHA256'));need(sha(p)==expected,'overlay hash mismatch '+str(p))
   if rel in overlays:
    # NIOLoopBound combined async overlay must retain the earlier rethrows port.
    need(name=='nio-async' and rel.endswith('NIOLoopBound.swift'),'unreviewed overlapping source overlays')
    need(b'NIO_SWIFT59_RETHROWS' in p.read_bytes(),'prior typed throws port lost')
   overlays[rel]=p
 output.mkdir(parents=True);nio=output/'swift-nio';count,links=copy_source(src,nio)
 for rel,p in overlays.items():(nio/rel).write_bytes(p.read_bytes())
 # Use fixed already-obtained versions within NIO's declared ranges. No network
 # resolution or declaration that these API combinations were typechecked.
 candidate=json.loads((BASE/'nio-core/candidate-dependencies.json').read_text())
 main=json.loads((ROOT/'deps/main-swift/catalog.json').read_text())
 wanted={'swift-atomics':'1.2.0','swift-collections':'1.1.4','swift-system':'1.4.0'};deps=[]
 for ident,version in wanted.items():
  row=next(x for x in main['packages'] if x['identity']==ident)
  need(row['version']==version,'candidate version changed '+ident)
  ledger=json.loads((ROOT/row['inventoryPath']).read_text())
  dep=ROOT/row['sourcePath']
  for r in ledger:
   need(r['included'] and r['kind']=='file','unsupported candidate source shape')
   need(sha(dep/r['path'])==r['sha256'],'candidate source mismatch '+ident)
  f,l=copy_source(dep,output/ident);deps.append({'identity':ident,'version':version,'revision':row['revision'],'files':f})
 p=nio/'Package.swift';text=p.read_text();original_manifest=text
 need(text.startswith('// swift-tools-version:6.1'),'unexpected NIO manifest directive')
 text=text.replace('// swift-tools-version:6.1','// swift-tools-version:5.9',1)
 text=text.replace('let historicalNIOPosixDependencyRequired: [Platform] = [.macOS, .iOS, .tvOS, .watchOS, .linux, .android]','''#if compiler(>=6.0)
let historicalNIOPosixDependencyRequired: [Platform] = [.macOS, .iOS, .tvOS, .watchOS, .linux, .android]
#else
let historicalNIOPosixDependencyRequired: [Platform] = [.macOS, .iOS, .tvOS, .watchOS, .linux]
#endif''')
 text=text.replace('let swiftSettings: [SwiftSetting] = [','''#if compiler(>=6.1)
let swiftSettings: [SwiftSetting] = [''',1).replace('    .enableExperimentalFeature("Lifetimes")\n]','''    .enableExperimentalFeature("Lifetimes")
]
#else
let swiftSettings: [SwiftSetting] = []
#endif''',1)
 text=text.replace('        settings.append(.enableUpcomingFeature("MemberImportVisibility"))','''        #if compiler(>=6.0)
        settings.append(.enableUpcomingFeature("MemberImportVisibility"))
        #endif''')
 # Force only the local fixed sources in this assembled candidate. Keep the
 # original conditional dependency graph verbatim in provenance, not silently
 # rely on an ambient SWIFTCI environment variable to disable network access.
 start=text.index('if Context.environment["SWIFTCI_USE_LOCAL_DEPS"] == nil {')
 end=text.index('// ---    STANDARD CROSS-REPO SETTINGS',start)
 text=text[:start]+'''package.dependencies += [
    .package(path: "../swift-atomics"),
    .package(path: "../swift-collections"),
    .package(path: "../swift-system"),
]

'''+text[end:]
 p.write_text(text)
 # No package.resolved copied as a fake resolver result. Original exact lock
 # lives in provenance outside this source-only assembled package.
 lock=nio/'Package.resolved'
 if lock.exists():lock.unlink()
 report={'schemaVersion':1,'kind':'complete assembled NIO source candidate; NOT a successful build','upstreamRevision':original['revision'],'originalFilesVerified':len(inventory),'copiedFiles':count,'symlinks':links,'overlaidFiles':len(overlays),'overlays':ports,'dependencies':deps,'originalManifestSHA256':hashlib.sha256(original_manifest.encode()).hexdigest(),'candidateManifestSHA256':sha(p),'sourceAssemblyComplete':True,'swift59SemanticCompilationVerified':False,'agentIntegrationApplied':False,'iosBuildPerformed':False,'remainingChecks':['Swift5.9.2 manifest evaluation and whole-target typecheck','Original and legacy NIO behavior tests','NIOEmbedded event-loop state and Swift5 concurrency diagnostics','kwwk/Crypto/TLS/HTTP2/API compatibility','Native iOS runtime/SDK and ownership semantics']}
 (output/'assembly.json').write_text(json.dumps(report,indent=2)+'\n');print(json.dumps(report,indent=2));return report
if __name__=='__main__':
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--output',type=Path,required=True);a=p.parse_args()
 try:assemble(a.output)
 except (ValueError,OSError,KeyError,StopIteration) as e:print(json.dumps({'sourceAssemblyComplete':False,'error':str(e)}));raise SystemExit(2)
