#!/usr/bin/env python3
"""Sign/stage a SOURCE-BUILT Minis and its isolated engine. Never installs."""
from pathlib import Path
import argparse, hashlib, importlib.util, json, os, plistlib, re, shutil, subprocess, tempfile, struct
ROOT=Path(__file__).resolve().parent.parent
MAGICS={b'\xcf\xfa\xed\xfe',b'\xfe\xed\xfa\xcf',b'\xca\xfe\xba\xbe',b'\xbe\xba\xfe\xca'}
class StageError(ValueError): pass

def digest(p):
    with Path(p).open('rb') as f:return hashlib.file_digest(f,'sha256').hexdigest()

def regular(p):
    p=Path(p)
    if not p.is_file() or p.is_symlink():raise StageError('Expected regular file: '+str(p))
    return p

def binary(p):
    p=regular(p)
    with p.open('rb') as f:data=f.read(32)
    if len(data)!=32 or data[:4]!=b'\xcf\xfa\xed\xfe':raise StageError('Expected thin arm64 Mach-O executable: '+str(p))
    _,cpu,subtype,kind,ncmds,cmdbytes,flags,reserved=struct.unpack('<8I',data)
    if cpu!=0x0100000c or kind!=2 or ncmds==0 or cmdbytes==0 or p.stat().st_size<32+cmdbytes:
        raise StageError('Invalid arm64 executable header: '+str(p))
    return p

def tree_files(root):
    root=Path(root).resolve()
    result=set()
    for p in root.rglob('*'):
        if p.is_symlink():raise StageError('Symlink in compiled payload: '+str(p))
        if p.is_file():result.add(p.resolve())
        elif not p.is_dir():raise StageError('Special file in payload: '+str(p))
    return result

def bind_tree(report,root):
    expected={Path(row['path']).resolve() for row in report['outputs'] if Path(row['path']).resolve().is_relative_to(root)}
    if tree_files(root)!=expected:raise StageError('Compiled payload file set differs from build report: '+str(root))

def checked_report(path, required):
    report=json.loads(regular(path).read_text())
    if report.get('schemaVersion')!=1 or report.get('buildAttempted') is not True or report.get('compilationSucceeded') is not True:
        raise StageError('Report does not establish successful actual compilation: '+str(path))
    sources=report.get('sourceInputs',[]);outputs=report.get('outputs',[])
    if not sources or not outputs:raise StageError('Report needs sourceInputs and outputs')
    for row in sources:
        rel=Path(row['path'])
        if rel.is_absolute() or '..' in rel.parts:raise StageError('Invalid source input path')
        if digest(regular(ROOT/rel))!=row['sha256']:raise StageError('Source changed since compilation: '+str(rel))
    seen={}
    for row in outputs:
        p=regular(row['path']).resolve()
        if digest(p)!=row['sha256']:raise StageError('Output changed since compilation: '+str(p))
        seen[p]=row['sha256']
    for p in required:
        p=binary(p).resolve()
        if p not in seen:raise StageError('Required binary is not bound to report: '+str(p))
    return report

def copy_tree(src,dst):
    src=Path(src)
    if not src.is_dir() or src.is_symlink():raise StageError('Expected directory: '+str(src))
    for p in src.rglob('*'):
        if p.is_symlink():
            target=p.resolve()
            if not target.is_relative_to(src.resolve()):raise StageError('Escaping symlink: '+str(p))
    shutil.copytree(src,dst,symlinks=True)

def run(args):
    p=subprocess.run([str(a) for a in args],stdout=subprocess.PIPE,stderr=subprocess.PIPE)
    if p.returncode:raise StageError('Command failed: '+str(args[0])+'\n'+p.stderr.decode(errors='replace')[-4000:])
    return p.stdout

def sign(path,entitlements,ldid):
    # A signature source plist alone is not evidence: read entitlements back.
    run([ldid,'-S'+str(entitlements),path])
    got=plistlib.loads(run([ldid,'-e',path]));expected=plistlib.loads(Path(entitlements).read_bytes())
    if got!=expected:raise StageError('Signed entitlement mismatch: '+str(path))

def audit_dyld(root,prefix,minimum_ios='15.0'):
    path=ROOT/'tools/devkit-dyld.py'
    spec=importlib.util.spec_from_file_location('minis_stage_dyld',path)
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
    try:return module.audit_payload(root,install_prefix=prefix,max_min_os=minimum_ios)
    except (ValueError,OSError) as exc:raise StageError('Packaged dyld path closure failed: '+str(exc)) from exc

def stage(args):
    profile=json.loads((ROOT/'Packaging/MinisDevKit/profiles.json').read_text())
    if profile.get('packageID')!='com.zengniu.minis.app' or profile.get('appBundleIdentifier')!='com.zengniu.minis.app' or profile.get('daemonRelativePath')!='usr/libexec/zengniu-minis-devkitd' or profile.get('workerDirectory')!='usr/libexec/zengniu-minis-devkit':
        raise StageError('Independent application install identity mismatch')
    minimum_ios=profile.get('minimumIOS', '15.0')
    if minimum_ios not in ('15.0', '16.0'):raise StageError('Unsupported minimumIOS in package profile')
    flavor=profile['bootstrapProfiles'][args.bootstrap]
    app=args.app.resolve();engine=args.engine.resolve();out=args.output.resolve()
    if not app.is_dir() or app.name!='ZengniuMinis.app':raise StageError('--app must be a compiled ZengniuMinis.app')
    names=profile['workerExecutables']
    need=[engine/profile['daemonRelativePath']]+[engine/profile['workerDirectory']/x for x in names]
    info=plistlib.loads(regular(app/'Info.plist').read_bytes())
    if info.get('CFBundleIdentifier')!=profile['appBundleIdentifier'] or info.get('CFBundleExecutable')!='ZengniuMinis':raise StageError('App identity does not match isolated client')
    if info.get('CFBundleShortVersionString')!=args.version:raise StageError('App display version must match Debian package version')
    extension_ids={'MinisShare.appex':'com.zengniu.minis.app.ShareExtension','AgentWidgetExtension.appex':'com.zengniu.minis.app.AgentWidget','MinisFileProvider.appex':'com.zengniu.minis.app.FileProvider'}
    app_binaries=[app/'ZengniuMinis']
    for name,identifier in extension_ids.items():
        folder=app/'PlugIns'/name
        ext=plistlib.loads(regular(folder/'Info.plist').read_bytes())
        if ext.get('CFBundleIdentifier')!=identifier:raise StageError('Extension identity mismatch: '+name)
        if any(ext.get(key)!=info.get(key) for key in ('CFBundleShortVersionString','CFBundleVersion')):raise StageError('App/extension version mismatch: '+name)
        app_binaries.append(folder/ext['CFBundleExecutable'])
    ar=checked_report(args.app_report,app_binaries);er=checked_report(args.engine_report,need)
    bind_tree(ar,app);bind_tree(er,engine)
    allowed_engine={Path(profile['daemonRelativePath'])}
    worker_root=Path(profile['workerDirectory'])
    for path in tree_files(engine):
        relative=path.relative_to(engine)
        if relative not in allowed_engine and not relative.is_relative_to(worker_root):
            raise StageError('Unexpected engine payload path: '+str(relative))
    if out==app or out.is_relative_to(app) or out==engine or out.is_relative_to(engine) or out==ROOT or out.is_relative_to(ROOT):
        raise StageError('Output must be outside source and input payloads')
    if not re.fullmatch(r'[0-9][0-9A-Za-z.+~:-]*',args.version):raise StageError('Invalid Debian version')
    for tool in (args.ldid,args.dpkg_deb):
        if not shutil.which(tool):raise StageError('Missing tool: '+tool)
    if out.exists() and (not out.is_dir() or any(out.glob('*.deb'))):raise StageError('Output must have no existing .deb')
    out.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='minis-stage-',dir=str(out)) as work:
        work=Path(work);root=work/'root';installed=root/flavor['prefix'].lstrip('/');installed.mkdir(parents=True)
        app_dest=installed/'Applications/ZengniuMinis.app';app_dest.parent.mkdir(parents=True)
        copy_tree(app,app_dest)
        # Discard stale bundle seals only in the staged copy.
        for item in sorted(app_dest.rglob('*'),key=lambda x:len(x.parts),reverse=True):
            if item.name=='_CodeSignature' and item.is_dir():shutil.rmtree(item)
            elif item.name=='embedded.mobileprovision' and item.is_file():item.unlink()
        # Sign framework/executable contents before the application itself.
        empty=work/'empty.plist';empty.write_bytes(plistlib.dumps({}))
        for p in sorted(app_dest.rglob('*'),key=lambda x:len(x.parts),reverse=True):
            if not p.is_file() or p.is_symlink() or p==app_dest/'ZengniuMinis':continue
            with p.open('rb') as f:magic=f.read(4)
            if magic in MAGICS:
                enclosing=next((a for a in p.parents if a.suffix=='.appex'),None)
                if enclosing and p.parent==enclosing:
                    mapping={'MinisShare.appex':'src/ios/ShareExtension/ShareExtension.entitlements','AgentWidgetExtension.appex':'src/ios/AgentWidget/AgentWidget.entitlements','MinisFileProvider.appex':'src/ios/FileProvider/FileProvider.entitlements'}
                    if enclosing.name not in mapping:raise StageError('Unknown extension '+enclosing.name)
                    ent=ROOT/mapping[enclosing.name]
                else:ent=empty
                sign(p,ent,args.ldid)
        daemon=installed/'usr/libexec/zengniu-minis-devkitd';daemon.parent.mkdir(parents=True,exist_ok=True)
        shutil.copy2(engine/profile['daemonRelativePath'],daemon);daemon.chmod(0o755)
        workers=installed/profile['workerDirectory'];copy_tree(engine/profile['workerDirectory'],workers)
        # All resources/runtime libraries are part of the exact, hashed engine set.
        for p in sorted(workers.rglob('*'),key=lambda x:len(x.parts),reverse=True):
            if p.is_file() and p.name not in names:
                with p.open('rb') as f:magic=f.read(4)
                if magic in MAGICS:sign(p,empty,args.ldid)
        for name in names:
            path=workers/name;path.chmod(0o755)
            sign(path,ROOT/('DevKit/Apelin/Packaging/Workers/'+name+'.entitlements'),args.ldid)
        sign(daemon,ROOT/'Packaging/MinisDevKit/Daemon.entitlements',args.ldid)
        sign(app_dest/'ZengniuMinis',ROOT/'Packaging/MinisDevKit/Minis.entitlements',args.ldid)
        for extension in (ROOT/'DevKit/Apelin/Extensions/Development').iterdir():
            if extension.is_dir() and (extension/'manifest.json').is_file():
                copy_tree(extension,installed/(profile['extensionDirectory']+'/'+extension.name))
        # Preserve Apelin's login-shell toolchain selection in the isolated
        # namespace; no guessed random RootHide prefix is written into it.
        profile_script=ROOT/'DevKit/Apelin/Packaging/profile.d/com.zengniu.minis.devkit.sh'
        profile_dest=installed/'etc/profile.d/com.zengniu.minis.devkit.sh'
        profile_dest.parent.mkdir(parents=True,exist_ok=True)
        shutil.copyfile(regular(profile_script),profile_dest);profile_dest.chmod(0o644)
        launch=plistlib.loads((ROOT/'DevKit/Apelin/Packaging/com.zengniu.minis.devkitd.plist').read_bytes())
        launch['ProgramArguments']=[flavor['prefix']+'/'+profile['daemonRelativePath']]
        if launch['MachServices']!={profile['serviceName']:True}:raise StageError('Service mismatch')
        launch_dir=installed/'Library/LaunchDaemons';launch_dir.mkdir(parents=True)
        (launch_dir/(profile['launchLabel']+'.plist')).write_bytes(plistlib.dumps(launch))
        debian=root/'DEBIAN';debian.mkdir()
        control='Package: '+profile['packageID']+'\nName: Minis-曾牛牛\nVersion: '+args.version+'\nArchitecture: '+flavor['architecture']+'\nMaintainer: Minis DevKit local build\nSection: Development\nPriority: optional\nIcon: https://gcore.jsdelivr.net/gh/ZengNiu01/openminis-ios15-build@318484bc6b6c22d3da28928396ceec6dc9f0c210/assets/branding/minis-cow-package-icon.png\nDepends: firmware (>= '+minimum_ios+'), uikittools, launchctl, wiki.qaq.irisin (>= 4.7.3), wiki.qaq.fila, wiki.qaq.ighostvt (>= 1.6.19), com.icli.icli (>= 0.11.0)\nDescription: Minis with isolated on-device development engine\n'
        (debian/'control').write_text(control)
        for name in ('postinst','prerm','postrm'):
            template=ROOT/('Packaging/MinisDevKit/'+name)
            if template.exists():
                path=debian/name;path.write_text(template.read_text().replace('@PREFIX@',flavor['prefix']));path.chmod(0o755)
        # Audit signed app + all extensions + daemon + workers + runtime libs
        # as one install tree. This verifies paths/platform floors, not AMFI,
        # system symbols, RootHide post-install rewriting or XPC health.
        dyld_audit=audit_dyld(root,flavor['prefix'],minimum_ios)
        # dpkg creates root-owned metadata without changing build-account ownership.
        temporary=work/'result.deb';run([args.dpkg_deb,'--root-owner-group','-Zgzip','-b',root,temporary])
        actual=run([args.dpkg_deb,'-f',temporary,'Package','Version','Architecture']).decode()
        for expected in (profile['packageID'],args.version,flavor['architecture']):
            if expected not in actual:raise StageError('Debian metadata mismatch')
        final=out/(profile['packageID']+'_'+args.version+'_'+flavor['architecture']+'.deb')
        os.replace(temporary,final)
        return {'schemaVersion':1,'package':str(final),'sha256':digest(final),'bootstrap':args.bootstrap,'installedOrExecuted':False,'signedEntitlementsReadBack':True,'dyldAudit':dyld_audit,'loginProfileSHA256':digest(profile_dest)}

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--app',type=Path,required=True);p.add_argument('--engine',type=Path,required=True)
    p.add_argument('--app-report',type=Path,required=True);p.add_argument('--engine-report',type=Path,required=True)
    p.add_argument('--bootstrap',choices=('rootless','roothide'),required=True);p.add_argument('--output',type=Path,required=True)
    p.add_argument('--version',default='1.15.20');p.add_argument('--ldid',default='ldid');p.add_argument('--dpkg-deb',default='dpkg-deb')
    a=p.parse_args()
    try:print(json.dumps(stage(a),indent=2));return 0
    except (StageError,OSError,KeyError,ValueError) as e:print(json.dumps({'ok':False,'error':str(e),'packageProduced':False}));return 2
if __name__=='__main__':raise SystemExit(main())
