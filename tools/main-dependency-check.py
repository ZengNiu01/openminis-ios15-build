#!/usr/bin/env python3
"""Offline source/lock integrity checks, NOT SwiftPM semantic resolution."""
import argparse,hashlib,json,os,pathlib,re,stat,sys
sys.dont_write_bytecode=True
ROOT=pathlib.Path(__file__).resolve().parents[1]
DIRECT={'swiftanthropic':('exact','2.2.0'),'swift-cmark':('from','0.4.0'),'swiftmath':('from','1.7.3'),'realtimecutvadlibrary':('from','1.0.0')}
def need(ok,msg):
 if not ok:raise ValueError(msg)
def sha(b):return hashlib.sha256(b).hexdigest()
def semver(v):
 need(isinstance(v,str) and re.fullmatch(r'\d+\.\d+\.\d+',v),'nonliteral semver');return tuple(map(int,v.split('.')))
def satisfies(actual,kind,low):
 a=semver(actual);l=semver(low)
 if kind=='exact':return a==l
 hi=(l[0],l[1]+1,0) if kind=='minor' else (l[0]+1,0,0)
 return l<=a<hi

def verify_pins(report,lock):
 need(lock.get('version')==2,'candidate lock version');pins=lock['pins'];by={p['identity']:p for p in pins};need(len(by)==len(pins),'duplicate pin identity')
 packages={p['identity']:p for p in report['packages'] if p['manifests']}
 need(set(by)==set(packages),'candidate package set differs from acquired manifest packages')
 for ident,pin in by.items():
  row=packages[ident];need(pin['state'].get('revision')==row['revision'] and pin['state'].get('version')==row['version'],'pin differs from reviewed official acquisition: '+ident)
  need(pin['location'].removesuffix('.git').lower()==row['repository'].lower(),'pin repository changed: '+ident)
  need(pin.get('kind')=='remoteSourceControl','pin kind')
 for ident,(kind,low) in DIRECT.items():need(satisfies(by[ident]['state']['version'],kind,low),'direct PBX range: '+ident)
 checked=0
 for edge in report['manifestEdges']:
  if edge['kind']=='local':continue
  ident=edge['identity'];need(ident in by,'unfetched package edge: '+ident);req=edge['requirement']
  if not req and edge.get('requirementTokens',{}).get('_1')==['.','upToNextMinor','(','from',':','"1.0.1"',')']:
   kind,low='minor','1.0.1'
  else:
   need(len(req)==1,'unsupported static requirement');kind,low=next(iter(req.items()));need(kind in ('from','exact'),'unsupported static requirement kind')
  need(satisfies(by[ident]['state']['version'],kind,low),'unsatisfied manifest edge '+edge['source']+' -> '+ident);checked+=1
 return checked

def link_bytes(path):
 # Read the link itself, including undecodable bytes and literal newlines.
 return os.readlink(os.fsencode(path))

def source_files(root):
 # Never stat through links. On the host-backed iSH filesystem, following
 # links during a full-tree walk can poison later readlink calls (ENOENT).
 # scandir's no-follow metadata also avoids following directory aliases.
 pending=[root]
 while pending:
  with os.scandir(pending.pop()) as entries:
   for entry in entries:
    if entry.is_symlink():yield pathlib.Path(entry.path)
    elif entry.is_dir(follow_symlinks=False):pending.append(pathlib.Path(entry.path))
    elif entry.is_file(follow_symlinks=False):yield pathlib.Path(entry.path)

def verify(base):
 import importlib.util
 spec=importlib.util.spec_from_file_location('reviewed_export_policy',ROOT/'tools/main-dependency-export.py')
 policy=importlib.util.module_from_spec(spec);spec.loader.exec_module(policy)
 report=json.loads((base/'catalog.json').read_text());lock=json.loads((base/'Package.resolved.candidate.json').read_text());checked=verify_pins(report,lock);files=0;omitted=0;expected_source=set();verified_digests={}
 # Obtain link paths from the authenticated inventory before enumerating the
 # host-backed filesystem. The later no-follow scan still checks exact members.
 link_targets={}
 ledgers={p['identity']:json.loads((base/'catalog'/(p['identity']+'.files.json')).read_text()) for p in report['packages']}
 for pkg in report['packages']:
  src=base/'src'/pathlib.Path(pkg['sourcePath']).name
  for item in ledgers[pkg['identity']]:
   if item['included'] and item['kind']=='symlink':
    rel=pathlib.PurePosixPath(item['path']);need(not rel.is_absolute() and '..' not in rel.parts,'unsafe link inventory path')
    p=src/item['path'];need(stat.S_ISLNK(p.lstat().st_mode),'source kind mismatch '+str(p));link_targets[p]=link_bytes(p)
 for pkg in report['packages']:
  ledger=json.loads((base/'catalog'/(pkg['identity']+'.files.json')).read_text());src=base/'src'/pathlib.Path(pkg['sourcePath']).name
  for item in ledger:
   p=src/item['path'];need('..' not in pathlib.PurePosixPath(item['path']).parts,'unsafe ledger path')
   if not item['included']:
    need(not os.path.lexists(p),'excluded asset exported: '+str(p));omitted+=1;continue
   expected_source.add(p.relative_to(base).as_posix())
   mode=p.lstat().st_mode
   need(stat.S_ISLNK(mode) if item['kind']=='symlink' else stat.S_ISREG(mode),'source kind mismatch '+str(p))
   b=link_targets[p] if item['kind']=='symlink' else p.read_bytes();need(sha(b)==item['sha256'],'source SHA256 mismatch '+str(p))
   verified_digests[p.relative_to(base).as_posix()]=sha(b)
   if item['kind']!='symlink':
    need(policy.exclusion(item['path'],b) is None,'compiled artifact exported '+str(p))
    need(item.get('category')==policy.category(item['path'],b),'resource classification changed '+str(p))
   files+=1
 actual={p.relative_to(base).as_posix() for p in source_files(base/'src')};need(actual==expected_source,'unexpected/untracked source files')
 for line in (base/'SHA256SUMS').read_text().splitlines():
  expected,rel=line.split('  ',1);p=base/rel;need('..' not in pathlib.PurePosixPath(rel).parts,'unsafe checksum path')
  observed=verified_digests[rel] if rel in verified_digests else sha(link_bytes(p) if stat.S_ISLNK(p.lstat().st_mode) else p.read_bytes())
  need(observed==expected,'SHA256SUMS mismatch '+rel)
 for flag in ('semanticResolutionVerified','sourceBuildReady','completeNativeClosure','swiftTypecheckPerformed','iosBuildPerformed'):need(report.get(flag) is False,'unsupported success claim '+flag)
 return {'integrity':'PASS','directRequirements':'4/4 static ranges satisfied','remoteManifestEdgesChecked':checked,'packages':len(report['packages']),'pins':len(lock['pins']),'exportedFiles':files,'excludedAssets':omitted,'sourceBuildReady':False,'semanticCompilationClaimed':False}
if __name__=='__main__':
 p=argparse.ArgumentParser();p.add_argument('--base',type=pathlib.Path,default=ROOT/'deps/main-swift');p.add_argument('--require-build-ready',action='store_true');a=p.parse_args()
 try:
  result=verify(a.base);print(json.dumps(result,ensure_ascii=False));sys.exit(2 if a.require_build_ready else 0)
 except (ValueError,KeyError,OSError,UnicodeError) as e:print('FAIL: '+str(e),file=sys.stderr);sys.exit(1)
