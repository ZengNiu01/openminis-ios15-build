#!/usr/bin/env python3
"""Independent complete delivery with current inventories and byte-level verification."""
from pathlib import Path
import os, stat, json, hashlib, zipfile, base64, shutil, zlib, subprocess
R = Path(__file__).resolve().parents[1]
O = Path('/var/minis/shared/minis-apelin/releases/1.15.5')
BASE = Path('/var/minis/shared/minis-apelin/project-picker-direct-20261209/Minis-ZN-Apelin-complete-source-project-picker-direct-20261209.zip')
BASE_SHA = '835965b9a8436af1793e6bce68648de5ee02abf0ee6e6e9886f42b8cad572ea6'
MANIFESTS = {'SOURCE-MANIFEST.json','ROOT-SOURCE-MANIFEST.json','CLOUD-SOURCE-MANIFEST.json'}
def sha(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()
def link_target(path):
    # Read in a fresh process: the mounted host may lose readlink resolution
    # after traversing long/case-aliased dependency directories.
    return subprocess.check_output(['python3', '-c', 'import os,sys;sys.stdout.buffer.write(os.fsencode(os.readlink(sys.argv[1])))', str(path)], cwd='/tmp')
def dump(path, value):
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False)+'\n')
assert sha(BASE) == BASE_SHA, 'baseline SHA differs'
O.mkdir(parents=True, exist_ok=True)
archive = O/'Minis-ZN-Apelin-1.15.5-complete-source.zip'
assert not archive.exists(), 'refusing to overwrite delivery'
report = json.loads((R/'docs/verification/project-picker-direct-20261209/report.json').read_text())
assert report['failed'] == 0, report
mode_source = (R/'src/ios/Agent/Chat/ToolCountAutomationMode.swift').read_text()
assert 'case off, compact50' in mode_source and 'if value == "compact30"' in mode_source
assert 'case .continue700: return 700' in mode_source
assert 'compactProgressCommitted = true' in (R/'src/ios/Agent/Chat/AIChatViewModel+Compaction.swift').read_text()
assert '<uncompacted-tail>' in (R/'src/ios/Agent/Chat/AIChatViewModel+ToolContinuation.swift').read_text()
assert 'automaticInterval: 60' in (R/'src/ios/DevelopmentKit/DevelopmentProviderBalance.swift').read_text()
assert 'automaticInterval: TimeInterval? = nil' in (R/'src/ios/Providers/Quota/QuotaStore.swift').read_text()
prior = {}
with zipfile.ZipFile(BASE) as z:
    assert len(z.namelist()) == len(set(z.namelist()))
    for info in z.infolist():
        mode = info.external_attr >> 16
        prior[info.filename] = {'sha256':hashlib.sha256(z.read(info)).hexdigest(), 'mode':stat.S_IMODE(mode), 'kind':'symlink' if stat.S_ISLNK(mode) else 'file'}
linkmap = {}
with zipfile.ZipFile(BASE) as baseline:
    for info in baseline.infolist():
        if stat.S_ISLNK(info.external_attr >> 16):
            path = R/info.filename
            actual = link_target(path)
            assert actual == baseline.read(info), 'symlink changed: '+info.filename
            linkmap[info.filename] = actual
rows=[]
for parent, dirs, files in os.walk(R, followlinks=False):
    dirs[:] = sorted(x for x in dirs if x not in {'.git','__pycache__','.pytest_cache','cloud-output'})
    links = [x for x in dirs if (Path(parent)/x).is_symlink()]
    dirs[:] = [x for x in dirs if x not in links]
    for name in sorted(files+links):
        p=Path(parent)/name; n=p.relative_to(R).as_posix()
        if n in MANIFESTS or p.suffix == '.pyc': continue
        s=p.lstat(); assert stat.S_ISREG(s.st_mode) or stat.S_ISLNK(s.st_mode), n
        row={'path':n,'kind':'symlink' if stat.S_ISLNK(s.st_mode) else 'file','mode':stat.S_IMODE(s.st_mode),'size':s.st_size}
        if row['kind'] == 'symlink':
            data=linkmap[n]; row.update(size=len(data),sha256=hashlib.sha256(data).hexdigest(),linkTargetBase64=base64.b64encode(data).decode())
        else: row['sha256']=sha(p)
        rows.append(row)
# Preserve historical fixture paths absent from the exported snapshot. Only
# dependency resources are eligible; production source may never be filled in.
existing = {row['path'] for row in rows} | MANIFESTS
with zipfile.ZipFile(BASE) as baseline:
    for name in sorted(set(prior) - existing):
        assert name.startswith('deps/'), 'missing production path: '+name
        info = baseline.getinfo(name); data = baseline.read(info)
        assert prior[name]['kind'] == 'file'
        rows.append({'path':name, 'kind':'file', 'mode':prior[name]['mode'],
                     'size':len(data), 'sha256':hashlib.sha256(data).hexdigest(),
                     'restoredBaselineBytes':base64.b64encode(data).decode()})
meta={'schemaVersion':4,'kind':'complete cumulative source 1.15.5; iOS15 source adapters and recorded interaction features; Apple build/device verification pending',
      'inventoryScope':'all packaged source/evidence excluding three generated root inventories; inventory hashes recorded externally',
      'excludedGeneratedInventoryPaths':sorted(MANIFESTS),'previousCompleteSourceSHA256':BASE_SHA,
      'files':sorted(rows,key=lambda x:x['path']), 'counts':{'files':sum(x['kind']=='file' for x in rows),'symlinks':sum(x['kind']=='symlink' for x in rows)},
      'verificationReport':'docs/verification/project-picker-direct-20261209/report.json','portableRegressionTests':report['testsExecuted'],'regressionFailed':0,
      'compact30Migration':'compact50 persisted to actual setting key','continuationModes':[300,500,700],
      'compactionProgress':'newly summarized history entries plus confirmed persistence step',
      'handoff':'persisted merged summary plus uncompacted tail; inherited settings and zero tool base',
      'projectMenuFixedOrderMinimumIOS':'16.0','ios15MenuOrderDeviceVerified':False,
      'swiftTypecheckExecuted':False,'xcodeBuildExecuted':False,'deviceTested':False,'userDeviceDeletionExecuted':False,
      'sourceBuildReadyOutOfBox':False,'legacyEvidence':'Prior reports/manifests in nested evidence directories are historical, not current inventories.'}
for name in sorted(MANIFESTS):
    p=R/name; dump(p,meta)
    rows.append({'path':name,'kind':'file','mode':stat.S_IMODE(p.stat().st_mode),'size':p.stat().st_size,'sha256':sha(p)})
rows.sort(key=lambda x:x['path'])
missing=sorted(set(prior)-{x['path'] for x in rows}); assert not missing, missing
changes=[]
for row in rows:
    old=prior.get(row['path'])
    if old is None or any(old[k]!=row[k] for k in ('sha256','mode','kind')):
        changes.append({'path':row['path'],'change':'added' if old is None else 'modified','beforeSHA256':old['sha256'] if old else None,'afterSHA256':row['sha256'],'mode':row['mode']})
dump(O/'SOURCE-CHANGES.json', {'baselineSHA256':BASE_SHA,'changedFiles':changes,'missingPreviousPaths':missing})
dump(O/'DELIVERY-INVENTORY.json', {'baselineSHA256':BASE_SHA,'files':rows})
print('Inventory',len(rows),'changed',len(changes),'missing',len(missing),flush=True)
temp=archive.with_suffix('.zip.partial')
with zipfile.ZipFile(temp,'w',zipfile.ZIP_DEFLATED,compresslevel=6,allowZip64=True) as z:
    for i,row in enumerate(rows):
        info=zipfile.ZipInfo(row['path']); info.create_system=3; info.compress_type=zipfile.ZIP_DEFLATED
        info.external_attr=((stat.S_IFLNK if row['kind']=='symlink' else stat.S_IFREG)|row['mode'])<<16
        data=base64.b64decode(row['restoredBaselineBytes']) if 'restoredBaselineBytes' in row else (base64.b64decode(row['linkTargetBase64']) if row['kind']=='symlink' else (R/row['path']).read_bytes())
        z.writestr(info,data)
        if i%10000==0: print('Packed',i,flush=True)
with zipfile.ZipFile(temp) as z:
    assert len(z.infolist())==len(rows)==len(set(z.namelist()))
    assert set(z.namelist())=={x['path'] for x in rows}
    for i,row in enumerate(rows):
        info=z.getinfo(row['path']); stored=info.external_attr>>16; kind=stat.S_IFLNK if row['kind']=='symlink' else stat.S_IFREG
        assert stat.S_IMODE(stored)==row['mode'] and stat.S_IFMT(stored)==kind, row['path']
        data=z.read(info); assert len(data)==row['size'] and zlib.crc32(data)==info.CRC
        assert hashlib.sha256(data).hexdigest()==row['sha256'], row['path']
        if 'restoredBaselineBytes' in row:
            assert data == base64.b64decode(row['restoredBaselineBytes'])
            continue
        source=R/row['path']; current=source.lstat()
        assert stat.S_IMODE(current.st_mode)==row['mode'] and stat.S_IFMT(current.st_mode)==kind
        if row['kind']=='symlink': assert data==base64.b64decode(row['linkTargetBase64'])==linkmap[row['path']]
        else: assert sha(source)==row['sha256'], 'source changed during packaging: '+row['path']
        if i%10000==0: print('Verified SHA/CRC/mode/type/link',i,flush=True)
os.replace(temp,archive)
result={'artifact':archive.name,'bytes':archive.stat().st_size,'sha256':sha(archive),'members':len(rows),'allMemberSHAAndCRCAndModeAndTypeVerified':True,
        'symlinkTargetsVerified':True,'exactMemberSetVerified':True,'duplicateMembers':False,'missingPreviousPaths':missing,'changedFileCount':len(changes),
        **{k:v for k,v in meta.items() if k not in {'files','kind'}}}
dump(O/'VERIFICATION.json',result)
(O/'SHA256SUMS').write_text(result['sha256']+'  '+archive.name+'\n')
shutil.copyfile(R/'INTEGRATION-1.15.5.zh-CN.md',O/'README.zh-CN.md')
print(json.dumps(result,indent=2,ensure_ascii=False),flush=True)
