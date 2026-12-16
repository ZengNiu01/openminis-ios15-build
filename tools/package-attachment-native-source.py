from pathlib import Path
import os,stat,json,hashlib,zipfile,base64,shutil,time,zlib
R=Path('/var/minis/workspace/mdv')
O=Path('/var/minis/shared/minis-apelin/attachment-native-build-20261209');O.mkdir(parents=True,exist_ok=True)
BASE=Path('/var/minis/shared/minis-apelin/root-integration-20261209/Minis-ZN-Apelin-complete-source-root-round3-20261209.zip')
BASE_SHA='57a7fcaa56edd5cbfed549fc908e962b35ca40ffe037a0610b3b5e6954cc8785'
def sha(p):
 h=hashlib.sha256()
 with p.open('rb') as f:
  for chunk in iter(lambda:f.read(1<<20),b''):h.update(chunk)
 return h.hexdigest()
assert sha(BASE)==BASE_SHA,'old package baseline differs'
archive=O/'Minis-ZN-Apelin-complete-source-attachment-native-build-20261209.zip'
assert not archive.exists(),'refusing overwrite completed delivery'
with zipfile.ZipFile(BASE) as z: prior=json.loads(z.read('CLOUD-SOURCE-MANIFEST.json'))
prior={x['path']:x for x in prior['files']}
rows=[]
for parent,dirs,files in os.walk(R,followlinks=False):
 dirs[:]=sorted(x for x in dirs if x not in {'.git','__pycache__','.pytest_cache','cloud-output'})
 links=[x for x in dirs if (Path(parent)/x).is_symlink()];dirs[:]=[x for x in dirs if x not in links]
 for name in sorted(files+links):
  p=Path(parent)/name;n=p.relative_to(R).as_posix()
  if n in {'CLOUD-SOURCE-MANIFEST.json','ROOT-SOURCE-MANIFEST.json'} or p.suffix=='.pyc':continue
  s=p.lstat();assert stat.S_ISREG(s.st_mode) or stat.S_ISLNK(s.st_mode),n
  row={'path':n,'kind':'symlink' if stat.S_ISLNK(s.st_mode) else 'file','mode':stat.S_IMODE(s.st_mode),'size':s.st_size}
  if row['kind']=='symlink':
   v=os.fsencode(os.readlink(p));row.update(size=len(v),sha256=hashlib.sha256(v).hexdigest(),linkTargetBase64=base64.b64encode(v).decode())
  else:row['sha256']=sha(p)
  rows.append(row)
report=json.loads((R/'docs/verification/integration-20261208/final-review/report.json').read_text())
assert report['failed']==0
meta={'kind':'complete cumulative root-round3 source + attachment native source ZIP import/environment defaults + completed retry and compaction fixes; no new iOS build/device execution',
 'inventoryScope':'all packaged source and evidence except these two generated inventories; their own hashes are in external DELIVERY-INVENTORY.json',
 'excludedGeneratedInventoryPaths':['CLOUD-SOURCE-MANIFEST.json','ROOT-SOURCE-MANIFEST.json'],
 'files':sorted(rows,key=lambda x:x['path']),'counts':{'files':sum(x['kind']=='file' for x in rows),'symlinks':sum(x['kind']=='symlink' for x in rows)},
 'previousCompleteSourceSHA256':BASE_SHA,'portableStandardRegressionTests':report['testsExecuted'],'standardRegressionFailed':report['failed'],
 'round2Tests':4,'round3Tests':8,'postReviewTests':6,'sourceArchiveSwiftFixtureTestsAddedNotExecuted':8,
 'xcodeBuildExecuted':False,'deviceTested':False,
 'ordinarySourceZIPBuildSupport':'imports new workspace only; real build configuration/native toolchain/SDK required; no automatic Theos/SwiftPM support',
 'legacySwift59Audit':'historical source inventory/overlay mismatch retained in earlier evidence; not claimed as native compilation passing'}
for name in ['ROOT-SOURCE-MANIFEST.json','CLOUD-SOURCE-MANIFEST.json']:
 p=R/name;p.write_text(json.dumps(meta,indent=2,ensure_ascii=False)+'\n')
 rows.append({'path':name,'kind':'file','mode':stat.S_IMODE(p.stat().st_mode),'size':p.stat().st_size,'sha256':sha(p)})
changes=[]
for row in rows:
 p=prior.get(row['path'])
 if p is None or any(p.get(k)!=row.get(k) for k in ['sha256','mode','kind']):changes.append({'path':row['path'],'change':'added' if p is None else 'modified','beforeSHA256':None if p is None else p['sha256'],'afterSHA256':row['sha256'],'mode':row['mode']})
missing=sorted(set(prior)-{x['path'] for x in rows})
assert not missing,missing
(O/'SOURCE-CHANGES.json').write_text(json.dumps({'baselineSHA256':BASE_SHA,'changedFiles':changes,'missingPreviousPaths':missing},indent=2,ensure_ascii=False)+'\n')
(O/'DELIVERY-INVENTORY.json').write_text(json.dumps({'baselineSHA256':BASE_SHA,'files':rows},indent=2,ensure_ascii=False)+'\n')
print('Inventory',len(rows),'changed',len(changes),'missing',len(missing),flush=True)
temp=archive.with_suffix('.zip.partial')
with zipfile.ZipFile(temp,'w',zipfile.ZIP_DEFLATED,compresslevel=6,allowZip64=True) as z:
 for i,row in enumerate(rows):
  n=row['path'];info=zipfile.ZipInfo(n);info.create_system=3;info.compress_type=zipfile.ZIP_DEFLATED
  info.external_attr=((stat.S_IFLNK if row['kind']=='symlink' else stat.S_IFREG)|row['mode'])<<16
  z.writestr(info,base64.b64decode(row['linkTargetBase64']) if row['kind']=='symlink' else (R/n).read_bytes())
  if i%10000==0:print('Packed',i,flush=True)
with zipfile.ZipFile(temp) as z:
 assert len(z.infolist())==len(rows);assert set(z.namelist())=={x['path'] for x in rows}
 for i,row in enumerate(rows):
  info=z.getinfo(row['path']);stored=info.external_attr>>16
  assert stat.S_IMODE(stored)==row['mode'];assert stat.S_IFMT(stored)==(stat.S_IFLNK if row['kind']=='symlink' else stat.S_IFREG)
  data=z.read(info);assert len(data)==row['size'];assert zlib.crc32(data)==info.CRC;assert hashlib.sha256(data).hexdigest()==row['sha256'],row['path']
  if row['kind']=='symlink':assert data==base64.b64decode(row['linkTargetBase64'])
  else:assert sha(R/row['path'])==row['sha256'],'source changed during packaging: '+row['path']
  if i%10000==0:print('Verified SHA/CRC/mode/type/link',i,flush=True)
os.replace(temp,archive)
result={'artifact':archive.name,'bytes':archive.stat().st_size,'sha256':sha(archive),'members':len(rows),'allMemberSHAAndCRCAndModeAndTypeVerified':True,'symlinkTargetsVerified':True,'duplicateMembers':False,'missingPreviousPaths':missing,**{k:v for k,v in meta.items() if k not in ['files','kind']}}
(O/'VERIFICATION.json').write_text(json.dumps(result,indent=2,ensure_ascii=False)+'\n')
(O/'SHA256SUMS').write_text(result['sha256']+'  '+archive.name+'\n')
shutil.copyfile(R/'ATTACHMENT-NATIVE-BUILD-20261209.zh-CN.md',O/'README.zh-CN.md')
print(json.dumps(result,indent=2,ensure_ascii=False),flush=True)
