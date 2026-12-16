#!/usr/bin/env python3
"""Read-only Apelin component/path inventory. Never launches a compiler or installs."""
import argparse,json,os,plistlib,shutil,sys
from pathlib import Path

BINARY_NAMES=('clang','clang++','swiftc','swift','swift-frontend','swift-driver','swiftc-5.9.2','swiftc-5.7.2')
SWIFT_COMPILER_NAMES=('swiftc','swiftc-5.9.2','swiftc-5.7.2')
PACKAGE_NAMES=frozenset(('swift','swift-5.9.2','swift-5.7.2','libllvm16','libllvm14','libiosexec1','ld64','build-essential'))

def package_inventory(paths):
    """Read only allowlisted public dpkg fields; never run dpkg or apt."""
    records=[];errors=[]
    for file in paths:
        file=Path(file)
        if not file.is_file():continue
        try:
            if file.stat().st_size>16*1024*1024:raise ValueError('dpkg status exceeds 16 MiB read limit')
            with file.open('rb') as stream:data=stream.read(16*1024*1024+1)
            if len(data)>16*1024*1024:raise ValueError('dpkg status exceeds 16 MiB read limit')
            for paragraph in data.decode('utf-8',errors='replace').replace('\r\n','\n').split('\n\n'):
                fields={}
                for line in paragraph.splitlines():
                    if line[:1].isspace() or ':' not in line:continue
                    key,value=line.split(':',1)
                    if key in ('Package','Version','Architecture','Status'):fields[key]=value.strip()
                if fields.get('Package') in PACKAGE_NAMES:
                    fields['statusFile']=str(file)
                    fields['installed']=fields.get('Status')=='install ok installed'
                    records.append(fields)
        except (OSError,ValueError) as e:errors.append({'statusFile':str(file),'error':str(e)})
    return {'records':records,'readErrors':errors,'queriedViaSubprocess':False,'absenceIsProofOfNotInstalled':False}

def path_info(path):
    path=Path(path)
    out={'name':path.name,'path':str(path),'exists':path.exists(),'isSymlink':path.is_symlink(),'regularFile':path.is_file(),'executable':os.access(path,os.X_OK)}
    if path.is_symlink():
        try:out['linkTarget']=os.readlink(path);out['resolvedPath']=str(path.resolve())
        except (OSError,RuntimeError) as e:out['error']=str(e)
    return out

def summarize_components(rows):
    output=[]
    if not isinstance(rows,list):return output
    for row in rows:
        if isinstance(row,str):output.append({'kind':row})
        elif isinstance(row,dict):output.append({k:row[k] for k in ('kind','selfCheckPassed') if k in row})
    return output

def inspect(bin_path=None,registry_paths=None,package_status_paths=None,rootless_prefix=Path('/var/jb')):
    candidates=[];origins={}
    def add(path,origin='declared-or-registered'):
        if path and str(path) not in [str(x) for x in candidates]:
            candidates.append(Path(path));origins[str(path)]=origin
    add(bin_path,'explicit-toolchain-bin')
    add(os.environ.get('APELIN_TOOLCHAIN_BIN'),'APELIN_TOOLCHAIN_BIN')
    current_clang=shutil.which('clang')
    if current_clang:add(Path(current_clang).parent,'PATH-clang-directory')
    prefix=Path(rootless_prefix)
    # Prioritize these three bounded paths before potentially large registries.
    for directory in (prefix/'usr/bin',prefix/'usr/lib/llvm-16/bin',prefix/'usr/lib/llvm-14/bin'):
        if directory.is_dir():add(directory,'rootless-external; not an Apelin CLT component')
    report={'schemaVersion':2,'mode':'read-only component inventory','compilerExecuted':False,'installedOrModified':False,'host':{'kernel':os.uname().sysname,'machine':os.uname().machine},'pathCommands':{},'toolchains':[],'registryRecords':[],'interpretation':[],'compilerCandidates':[],'runtimeVersionVerified':False,'SDKImportVerified':False,'compilerAutomaticallySelected':False}
    osv=Path('/System/Library/CoreServices/SystemVersion.plist')
    if osv.is_file():
        try:
            data=plistlib.loads(osv.read_bytes());report['host'].update({k:data[k] for k in ('ProductName','ProductVersion') if k in data})
        except (OSError,ValueError) as e:report['host']['readError']=str(e)
    for name in BINARY_NAMES:report['pathCommands'][name]=shutil.which(name)
    if registry_paths is None:registry_paths=[Path('/var/mobile/Documents/wiki.qaq.apelin/Environment/Toolchains/registry.json'),Path('/var/mobile/Documents/dev.openminis.devkit/Environment/Toolchains/registry.json')]
    for registry in registry_paths:
        registry=Path(registry)
        if not registry.is_file():continue
        try:
            if registry.stat().st_size>2*1024*1024:raise ValueError('registry exceeds 2 MiB read limit')
            value=json.loads(registry.read_text())
            if not isinstance(value,dict) or not isinstance(value.get('toolchains',[]),list):raise ValueError('registry toolchains must be an array')
            for record in value.get('toolchains',[])[:64]:
                if not isinstance(record,dict):continue
                # Explicit allowlist: no credentials, environment dump or chat data.
                entry={k:record[k] for k in ('id','version','path','default') if k in record}
                entry['components']=summarize_components(record.get('components',[]))
                entry['registry']=str(registry);report['registryRecords'].append(entry)
                path=record.get('path')
                if isinstance(path,str) and path.startswith('/'):
                    base=Path(path);add(base/'usr/bin');add(base/'bin')
        except (OSError,ValueError,TypeError) as e:report['registryRecords'].append({'registry':str(registry),'error':str(e)})
    # Rootless uses a stable bootstrap prefix. This bounded one-level scan
    # covers installed-but-unregistered trees without searching user storage.
    for parent in (Path('/var/jb/usr/lib/apelin/toolchains'),Path('/var/jb/usr/lib/minis-devkit/toolchains')):
        if parent.is_dir() and not parent.is_symlink():
            for base in sorted(parent.iterdir())[:32]:
                if base.is_dir() and not base.is_symlink():add(base/'usr/bin');add(base/'bin')
    if package_status_paths is None:package_status_paths=[prefix/'var/lib/dpkg/status',prefix/'Library/dpkg/status']
    report['packages']=package_inventory(package_status_paths)
    for directory in candidates[:96]:
        binaries=[path_info(directory/name) for name in BINARY_NAMES]
        origin=origins[str(directory)]
        report['toolchains'].append({'binDirectory':str(directory),'origin':origin,'binaries':binaries})
        for row in binaries:
            if row['name'] in SWIFT_COMPILER_NAMES and row['regularFile'] and row['executable']:
                report['compilerCandidates'].append({'path':row['path'],'origin':origin,'discoveredName':row['name'],'runtimeVersion':None,'runtimeVersionVerified':False,'matchesCLT153Swift510':None,'projectCompatibilityVerified':False})
    for name in SWIFT_COMPILER_NAMES:
        path=report['pathCommands'][name]
        if path and path not in [row['path'] for row in report['compilerCandidates']]:
            report['compilerCandidates'].append({'path':path,'origin':'PATH','discoveredName':name,'runtimeVersion':None,'runtimeVersionVerified':False,'matchesCLT153Swift510':None,'projectCompatibilityVerified':False})
    swift_in_path=any(bool(report['pathCommands'][name]) for name in SWIFT_COMPILER_NAMES)
    swift_elsewhere=bool(report['compilerCandidates'])
    broken=any(row['name'] in SWIFT_COMPILER_NAMES and row['isSymlink'] and not row['exists'] for tc in report['toolchains'] for row in tc['binaries'])
    records=report['registryRecords'];swift_recorded=any(any(x.get('kind')=='swift' for x in r.get('components',[])) for r in records)
    if swift_in_path:report['interpretation'].append('A swiftc or versioned swiftc candidate is on PATH; startup and SDK import are still untested by this inventory.')
    elif swift_elsewhere:report['interpretation'].append('An executable swiftc candidate exists in a listed native toolchain but is not on PATH; verify the project-bound toolchain, do not relabel its version.')
    elif broken:report['interpretation'].append('A swiftc symlink exists but its target is missing; this is a component/layout defect, not proof of an ABI failure.')
    elif records and not swift_recorded:report['interpretation'].append('Readable registered toolchains have no Swift component. Base C/Objective-C tools do not include swiftc automatically.')
    else:report['interpretation'].append('No executable swiftc found in the bounded declared/registered locations. This is not a full-device search and does not prove Swift is impossible on this OS.')
    if any(row.get('installed') and row.get('Package') in ('swift-5.9.2','swift-5.7.2') for row in report['packages']['records']):
        report['interpretation'].append('dpkg records an installed versioned Swift package; package metadata alone does not prove its compiler can start or import this SDK.')
    if any(row['discoveredName'].startswith('swiftc-') for row in report['compilerCandidates']):
        report['interpretation'].append('A versioned Procursus-style path is an independent candidate, not proof of Apelin CLT15.3 Swift5.10 or Swift6 compatibility. No compiler is automatically registered or selected.')
    report['swiftCompilerFound']=swift_in_path or swift_elsewhere
    report['fullMinisBuildVerified']=False
    return report

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--toolchain-bin',type=Path);p.add_argument('--registry',type=Path,action='append');a=p.parse_args()
    try:print(json.dumps(inspect(a.toolchain_bin,a.registry),ensure_ascii=False,indent=2));return 0
    except (OSError,ValueError,TypeError) as e:print(json.dumps({'error':str(e),'compilerExecuted':False,'installedOrModified':False}));return 2
if __name__=='__main__':raise SystemExit(main())
