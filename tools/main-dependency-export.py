#!/usr/bin/env python3
"""Export reviewed official archives as source-only files with exclusion ledger.
No Swift manifest evaluation, package resolution, installer, build, or main edits.
"""
import argparse,hashlib,importlib.util,json,pathlib,re,shutil,sys,tarfile
sys.dont_write_bytecode=True
ROOT=pathlib.Path(__file__).resolve().parents[1]
WORK=pathlib.Path('/var/minis/workspace/main-dependency-work')
OUT=ROOT/'deps/main-swift'
DIRECT={'swiftanthropic','swift-cmark','swiftmath','realtimecutvadlibrary'}
NATIVE={'realtimecutvadcxxlibrary','realtimecutvadlibraryforxcframework','webrtc-audio-processing','abseil-cpp'}
ALIASES={'swift-nio':'n','swift-docc-plugin':'docc','swift-nio-transport-services':'niots','realtimecutvadlibraryforxcframework':'vad-distribution'}
def sha(b):return hashlib.sha256(b).hexdigest()
def emit(p,d):p.parent.mkdir(parents=True,exist_ok=True);p.write_text(json.dumps(d,ensure_ascii=False,indent=2)+'\n')
def exclusion(path,b):
    """Keep fonts/models/images/binary plists/fixtures; omit compiled products only.
    File execute permission is not executable code: keep scripts and sources.
    Git LFS pointers remain source metadata, with missing object noted separately.
    """
    parts=pathlib.PurePosixPath(path).parts
    if any(x.lower().endswith(('.framework','.xcframework','.app')) for x in parts):
        return 'precompiled Apple framework/application bundle; not source delivery'
    suffix=pathlib.Path(path).suffix.lower()
    if suffix in {'.a','.lib'}:return 'precompiled static library/archive'
    if suffix in {'.dylib','.so','.dll','.tbd'} or re.search(r'\.so\.\d',path):return 'precompiled dynamic library or binary-link stub'
    if suffix in {'.o','.obj','.bc','.metallib','.cubin','.ptx'}:return 'precompiled object/IR/device code'
    if suffix in {'.ipa','.deb','.exe','.msi','.apk','.aab','.dmg','.pkg'}:return 'application/installer distribution artifact'
    if b.startswith(b'\x7fELF'):return 'ELF compiled executable/library/object magic'
    if b[:4] in (b'\xfe\xed\xfa\xce',b'\xce\xfa\xed\xfe',b'\xfe\xed\xfa\xcf',b'\xcf\xfa\xed\xfe',b'\xca\xfe\xba\xbe',b'\xbe\xba\xfe\xca',b'\xca\xfe\xba\xbf',b'\xbf\xba\xfe\xca'):return 'Mach-O compiled executable/library/object magic'
    if b.startswith(b'!<arch>\n'):return 'compiled archive magic'
    if len(b)>=64 and b[:2]==b'MZ':
        pe=int.from_bytes(b[60:64],'little')
        if b[pe:pe+4]==b'PE\0\0':return 'PE compiled executable/library magic'
    return None

def category(path,b):
    if b.startswith(b'version https://git-lfs.github.com/spec/v1'):return 'lfs-pointer-missing-object'
    if pathlib.Path(path).suffix.lower() in {'.onnx','.ort','.tflite','.pb'}:return 'runtime-model-resource'
    if pathlib.Path(path).suffix.lower() in {'.otf','.ttf','.woff','.woff2'}:return 'runtime-font-resource'
    if b.startswith(b'bplist'):return 'binary-plist-resource'
    if any(x.lower() in ('test','tests','test_data','testdata','fuzz_corpus','fuzzing') for x in pathlib.PurePosixPath(path).parts):return 'source-or-test-fixture'
    if b'\0' in b:return 'non-executable-binary-resource-or-fixture'
    try:b.decode('utf-8');return 'source-or-text-metadata'
    except UnicodeDecodeError:return 'non-executable-binary-resource-or-fixture'

def main():
 spec=importlib.util.spec_from_file_location('catalog',ROOT/'tools/minis-source-catalog.py');mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod)
 OUT.mkdir(parents=True,exist_ok=True);packages=[];pins=[];edges=[];exported=0;omitted=0
 for ev in sorted((WORK/'evidence').glob('*/acquisition.json')):
  rec=json.loads(ev.read_text());ident=rec['identity'];assert not rec.get('mismatches'),ident
  archive=WORK/'archives'/f'{ident}-{rec["revision"]}.tar.gz';assert sha(archive.read_bytes())==rec['archiveSHA256']
  dest=OUT/'src'/ALIASES.get(ident,ident);dest.mkdir(parents=True,exist_ok=True)
  treepath=ev.parent/'tree.json';tree=json.loads(treepath.read_text()) if treepath.exists() else None
  expected={f['path']:f for f in tree['tree'] if f['type']=='blob'} if tree else {}
  ledger=[];manifests=[];archivepaths=set();gitchecked=0
  with tarfile.open(archive) as tf:
   for f in tf.getmembers():
    parts=pathlib.PurePosixPath(f.name).parts[1:]
    if not parts or f.isdir():continue
    rel='/'.join(parts);assert '..' not in parts and not pathlib.PurePosixPath(rel).is_absolute()
    assert not f.islnk(),'hardlink not supported'
    b=f.linkname.encode() if f.issym() else tf.extractfile(f).read();archivepaths.add(rel)
    gitsha=hashlib.sha1(b'blob '+str(len(b)).encode()+b'\0'+b).hexdigest()
    if tree:assert rel in expected and gitsha==expected[rel]['sha'],ident+':'+rel;gitchecked+=1
    reason=exclusion(rel,b);p=dest/rel
    row={'path':rel,'bytes':len(b),'sha256':sha(b),'gitBlobSHA1':gitsha,'gitTreeVerified':bool(tree),'kind':'symlink' if f.issym() else 'file','included':reason is None,'reason':reason,'category':category(rel,b),'executablePermission':bool(f.mode&0o111)}
    if reason:
     omitted+=1
     if p.is_symlink() or p.is_file():p.unlink()
    else:
     p.parent.mkdir(parents=True,exist_ok=True)
     if f.issym():
      target=(p.parent/f.linkname).resolve();assert target.is_relative_to(dest.resolve()),'escaping symlink'
      if not p.is_symlink():p.symlink_to(f.linkname)
      got=str(p.readlink()).encode()
     else:p.write_bytes(b);p.chmod(f.mode&0o777);got=p.read_bytes()
     assert sha(got)==row['sha256'],'host path truncation/collision: '+str(p)
     exported+=1
    if re.fullmatch(r'Package(?:@swift-[0-9.]+)?\.swift',rel):
     scanned=mod.scan_manifest(b);scanned.update(path=rel,sha256=sha(b),platformDeclaration=__import__('re').findall(r'platforms\s*:\s*\[([^]]*)\]',b.decode(),__import__('re').S));manifests.append(scanned)
     for dep in scanned['dependencies']:edges.append(dict(source=ident,manifest=rel,**dep))
    ledger.append(row)
  if tree:assert archivepaths==set(expected),'missing or extra archive blobs: '+ident
  # Read ALL exported files again after other writes to catch alias/truncation collisions.
  for row in ledger:
   if not row['included']:continue
   p=dest/row['path'];b=str(p.readlink()).encode() if row['kind']=='symlink' else p.read_bytes();assert sha(b)==row['sha256'],ident+':'+row['path']
  emit(OUT/'catalog'/f'{ident}.files.json',ledger)
  for p in ev.parent.iterdir():
   if p.suffix=='.json':(OUT/'provenance'/ident).mkdir(parents=True,exist_ok=True);shutil.copyfile(p,OUT/'provenance'/ident/p.name)
  packages.append(dict(**rec,role='direct' if ident in DIRECT else 'native-support' if ident in NATIVE else 'transitive-package-declaration',sourcePath=dest.relative_to(ROOT).as_posix(),inventoryPath=f'deps/main-swift/catalog/{ident}.files.json',sourceFileCount=sum(x['included'] for x in ledger),excludedFileCount=sum(not x['included'] for x in ledger),archiveGitBlobsVerified=gitchecked if tree else None,manifests=manifests))
  if ident not in NATIVE:
   pins.append({'identity':ident,'kind':'remoteSourceControl','location':rec['repository']+('.git' if ident in {'realtimecutvadlibrary','async-http-client','swift-nio','swift-nio-ssl','swift-nio-http2','swift-nio-extras','swift-nio-transport-services','swift-log','swift-atomics','swift-algorithms','swift-collections','swift-system'} else ''),'state':{'revision':rec['revision'],'version':rec['version']}})
 lock={'pins':sorted(pins,key=lambda p:p['identity']),'version':2};emit(OUT/'Package.resolved.candidate.json',lock)
 report={'schemaVersion':1,'reviewDate':'2026-12-06','status':'reviewed-source-acquisition-with-explicit-build-blockers','notOriginalUpstreamLock':True,'candidateLockNotResolverOutput':True,'swiftVersionTarget':'5.9.2','sdkTarget':'17.2','hostTarget':'iPhone13ProMax iOS16.1.1','scope':'four remote main-app packages plus conservative root-manifest declaration closure; excludes separate local Apelin workspace graph','sourceOnlyPolicy':'UTF8 source and metadata; binary assets inventoried, not exported; fetched scripts never executed','packages':packages,'manifestEdges':edges,'counts':{'packages':len(packages),'swiftPMPins':len(pins),'exportedFiles':exported,'excludedFiles':omitted},'semanticResolutionVerified':False,'sourceBuildReady':False,'completeNativeClosure':False,'swiftTypecheckPerformed':False,'iosBuildPerformed':False,'blockers':['VAD still declares binaryTarget; C++ sources found in official sibling repository, but no binary-to-source provenance proof','ONNX Runtime 1.20.0 source and its native dependency closure not acquired; official URLs attempted returned HTTP 404','WebRTC Meson Abseil patch not acquired; declared hash and URL retained in wrap','VAD C++ Xcode target requires iOS18.2 despite project-level15.6; needs reviewed device17.2 recipe for iOS16.1.1','SwiftMath fonts/binary metric plists and VAD ONNX models intentionally excluded; source-only export is not resource-complete','No SwiftPM semantic resolution or Swift5.9.2 compilation; computed/conditional/variant manifests retained for review','Candidate does not merge independent Apelin pins; URL aliases apple/swift-docc-plugin versus swiftlang must be handled explicitly']}
 emit(OUT/'catalog.json',report)
 sums=[]
 for p in sorted(OUT.rglob('*')):
  if not p.is_file() and not p.is_symlink():continue
  if p.name=='SHA256SUMS':continue
  b=str(p.readlink()).encode() if p.is_symlink() else p.read_bytes();sums.append(sha(b)+'  '+p.relative_to(OUT).as_posix())
 (OUT/'SHA256SUMS').write_text('\n'.join(sums)+'\n');print(json.dumps(report['counts']))
if __name__=='__main__':main()
