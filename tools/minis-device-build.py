#!/usr/bin/env python3
"""Apelin source-build orchestration: compile app+engine, then sign/package.
Dependencies and compiled Apple resource caches must already be prepared.
No package installation is performed by this script.
"""
import argparse, hashlib, importlib.util, json, os, shutil, subprocess, sys, tempfile
from pathlib import Path
ROOT=Path(__file__).resolve().parent.parent
class BuildError(ValueError):pass

def module(name,file):
    s=importlib.util.spec_from_file_location(name,ROOT/'tools'/file);m=importlib.util.module_from_spec(s);s.loader.exec_module(m);return m

def run(argv,env=None):
    p=subprocess.run([str(a) for a in argv],env=env)
    if p.returncode:raise BuildError('Source build stage failed (%d): %s'%(p.returncode,argv[1]))

def checked_cache(config,key):
    record=config.get(key)
    if not isinstance(record,dict):raise BuildError('Missing '+key+' in device-build.local.json; prepare dependency/resource cache per docs/DEVICE-DRIVER.md and docs/DEVKIT-BUILD.md')
    path=Path(record.get('path',''))
    if not path.is_absolute():path=ROOT/path
    if path.is_symlink() or not path.is_file():raise BuildError('Missing regular '+key+' manifest: '+str(path))
    expected=record.get('sha256')
    with path.open('rb') as f:actual=hashlib.file_digest(f,'sha256').hexdigest()
    if expected!=actual:raise BuildError(key+' manifest SHA-256 mismatch')
    return path,actual

def compatibility_check(selected_profile,bootstrap,sdk,swiftc):
    expected={'dopamine-rootless-clt15.3':'rootless','roothide-swift5.9.2-sdk17.2':'roothide'}
    if selected_profile not in expected:raise BuildError('Unknown compatibility profile: '+str(selected_profile))
    if bootstrap!=expected[selected_profile]:raise BuildError('Selected compatibility profile requires '+expected[selected_profile])
    compat=module('minis_clt_compat','minis-compatibility.py').report(ROOT,sdk,swiftc,profile_name=selected_profile)
    blockers=[x for x in compat['checks'] if x['status']=='blocked' and x['kind'] in ('environment','source')]
    if blockers:raise BuildError('Selected compatibility blockers: '+json.dumps(blockers,ensure_ascii=False))
    return compat

def build(args):
    run([sys.executable,ROOT/'tools/build-identity.py','--runtime-audit'])
    pre=module('apelin_contract','apelin-preflight.py')
    if args.external:
        checks=pre.external_checks(ROOT,os.environ)
        blockers=[x for x in checks if x['status']!='observed']
        if blockers:raise BuildError('Apelin environment: '+json.dumps(blockers,ensure_ascii=False))
        bootstrap=os.environ['APELIN_BOOTSTRAP'];output=Path(os.environ['APELIN_PACKAGE_DIR']).resolve()
    else:
        bootstrap=args.bootstrap
        if not bootstrap or not args.output:raise BuildError('Use --bootstrap rootless|roothide --output <fresh output dir> outside Apelin')
        output=args.output.resolve()
    config_path=args.config.resolve()
    if args.config.is_symlink() or not config_path.is_file():raise BuildError('Missing device-build.local.json. This checkout includes drivers, not prepared SDK/Swift packages/resource caches. See docs/DEVICE-BUILD.zh-CN.md.')
    config=json.loads(config_path.read_text())
    if config.get('schemaVersion')!=1:raise BuildError('Unsupported device build config version')
    sdk=Path(os.environ.get('SDKROOT',config.get('sdk','/SDKROOT_REQUIRED'))).resolve()
    if not sdk.is_dir():raise BuildError('SDKROOT is not an existing iPhoneOS SDK')
    toolbin=os.environ.get('APELIN_TOOLCHAIN_BIN')
    swiftc=config.get('swiftc') or (str(Path(toolbin)/'swiftc') if toolbin else shutil.which('swiftc'))
    clang=config.get('clang') or (str(Path(toolbin)/'clang') if toolbin else shutil.which('clang'))
    clangxx=config.get('clangxx') or (str(Path(toolbin)/'clang++') if toolbin else shutil.which('clang++'))
    if not all((swiftc,clang,clangxx)):raise BuildError('Actual device Swift/C/C++ compilers are missing')
    selected_profile=config.get('compatibilityProfile')
    if selected_profile:
        compatibility_check(selected_profile,bootstrap,sdk,swiftc)
    app_cache,app_sha=checked_cache(config,'appCache');engine_cache,engine_sha=checked_cache(config,'engineCache')
    config_name=os.environ.get('APELIN_CONFIGURATION','release')
    if config_name!='release':raise BuildError('This first direct Minis driver supports Release only. Select Release in Apelin.')
    target=config.get('target','arm64-apple-ios16.0')
    tempbase=Path(os.environ.get('TMPDIR',tempfile.gettempdir())).resolve()
    if not tempbase.is_dir():raise BuildError('TMPDIR missing')
    if output.exists() and any(output.glob('*.deb')):raise BuildError('Output already contains .deb; use a fresh per-build directory')
    output.mkdir(parents=True,exist_ok=True)
    # Build work remains available on failure for compiler diagnostics. It never
    # becomes a package until all commands, hashes and signature readbacks pass.
    work=Path(tempfile.mkdtemp(prefix='minis-device-',dir=tempbase))
    app_report=work/'app.report.json';engine_report=work/'engine.report.json'
    print('Build work directory: '+str(work),flush=True)
    run([sys.executable,ROOT/'tools/minis-compile.py','--sdk',sdk,'--swiftc',swiftc,'--clang',clang,'--clangxx',clangxx,'--cache',app_cache,'--cache-sha256',app_sha,'--output',work/'app','--report',app_report])
    engine_args=[sys.executable,ROOT/'tools/devkit-build.py','--build','--cache',engine_cache,'--swiftc',swiftc,'--sdk',sdk,'--target',target,'--output',work/'engine','--report',engine_report]
    if config.get('swiftResourceDirectory'):engine_args += ['--resource-dir',config['swiftResourceDirectory']]
    run(engine_args)
    # Confirm both cache manifests still have the approved content.
    if checked_cache(config,'appCache')[1]!=app_sha or checked_cache(config,'engineCache')[1]!=engine_sha:raise BuildError('Dependency cache changed during build')
    run([sys.executable,ROOT/'tools/minis-stage.py','--app',work/'app/products/ZengniuMinis.app','--engine',work/'engine','--app-report',app_report,'--engine-report',engine_report,'--bootstrap',bootstrap,'--output',output,'--version',config.get('packageVersion','1.15+devkit0.1')])
    packages=list(output.glob('*.deb'))
    if len(packages)!=1 or packages[0].is_symlink() or not packages[0].is_file():raise BuildError('Completed build did not publish exactly one regular package')
    return {'ok':True,'sourceBuildCompleted':True,'package':str(packages[0]),'workDirectory':str(work),'installed':False}

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--external',action='store_true');p.add_argument('--config',type=Path,default=ROOT/'device-build.local.json')
    p.add_argument('--bootstrap',choices=('rootless','roothide'));p.add_argument('--output',type=Path)
    p.add_argument('--json',action='store_true',help='machine-readable final result (compiler logs remain separate)')
    a=p.parse_args()
    try:print(json.dumps(build(a),indent=2));return 0
    except (OSError,ValueError,KeyError,TypeError) as e:
        report={'ok':False,'sourceBuildCompleted':False,'packageProduced':False,'error':str(e),'checks':[]}
        if a.external:
            report['checks']=module('apelin_contract_error','apelin-preflight.py').external_checks(ROOT,os.environ)
        print(json.dumps(report,ensure_ascii=False),file=sys.stdout if a.json else sys.stderr);return 2
if __name__=='__main__':raise SystemExit(main())
