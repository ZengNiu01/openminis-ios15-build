#!/usr/bin/env python3
"""Run portable integration gates. Passing does NOT mean iOS compilation passed."""
import argparse, datetime, hashlib, json, os, re, subprocess, sys, tempfile
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
SUITES=('apelin','minis-compile','devkit-build','devkit-cache-build','native','ffmpeg','rclone','stage','app-cache','compatibility','source-requirements','source-catalog','probe','resource','local-backport-fdt','nio-port','agent-kwwk')

def source_inputs():
    """Bind evidence to portable project bytes, excluding generated QA/manifest."""
    rows=[];regular=[];links=[];pending=[ROOT]
    while pending:
        with os.scandir(pending.pop()) as entries:
            for entry in entries:
                path=Path(entry.path);rel=path.relative_to(ROOT)
                if any(p in ('__pycache__','.git') for p in rel.parts) or path.suffix=='.pyc':continue
                if str(rel)=='SOURCE-MANIFEST.json' or rel.parts[:2]==('docs','verification'):continue
                if entry.is_symlink():links.append(path)
                elif entry.is_dir(follow_symlinks=False):pending.append(path)
                elif entry.is_file(follow_symlinks=False):regular.append(path)
                else:raise ValueError('Special source file: '+str(rel))
    for path in links:
        data=os.readlink(os.fsencode(path));target=os.fsdecode(data)
        if os.path.isabs(target) or not Path(os.path.normpath(str(path.parent/target))).is_relative_to(ROOT):
            raise ValueError('Source symlink escapes project: '+str(path.relative_to(ROOT)))
        rows.append({'path':path.relative_to(ROOT).as_posix(),'kind':'symlink','bytes':len(data),'sha256':hashlib.sha256(data).hexdigest()})
    for path in regular:
        with path.open('rb') as stream:digest=hashlib.file_digest(stream,'sha256').hexdigest()
        rows.append({'path':path.relative_to(ROOT).as_posix(),'kind':'file','bytes':path.stat().st_size,'sha256':digest})
    rows.sort(key=lambda row:row['path'])
    value=hashlib.sha256(json.dumps(rows,ensure_ascii=False,sort_keys=True,separators=(',',':')).encode()).hexdigest()
    return {'sha256':value,'fileCount':len(rows),'files':rows,'excludes':['__pycache__','.git','*.pyc','SOURCE-MANIFEST.json','docs/verification/']}

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output',type=Path,help='fresh report/log directory, defaults to a temporary directory')
    parser.add_argument('--timeout',type=int,default=240,help='per gate timeout in seconds')
    args=parser.parse_args()
    if args.timeout<1:parser.error('--timeout must be positive')
    output=args.output.resolve() if args.output else Path(tempfile.mkdtemp(prefix='minis-integration-'))
    if output.is_relative_to(ROOT):parser.error('--output must be outside the source tree')
    if output.exists() and any(output.iterdir()):parser.error('--output must be empty or absent; stale evidence is not reused')
    output.mkdir(parents=True,exist_ok=True)
    inputs_before=source_inputs()
    py=sys.executable
    commands=[('runtime-source',[py,'src/ios/DevelopmentKit/Tests/check_source.py','DevKit/Apelin'],0),('runtime-routed-input',[py,'src/ios/DevelopmentKit/Tests/test_routed_input.py'],0)]
    commands.extend((name,[py,'-m','unittest','discover','-s','tools/'+name+'-tests','-v'],0) for name in SUITES)
    commands.extend([
        ('libgit2-source-integrity',[py,'tools/libgit2-source-verify.py','--check'],0),
        ('main-dependency-integrity',[py,'tools/main-dependency-check.py'],0),
        ('main-dependency-regression',[py,'tools/main-dependency-tests.py'],0),
        ('main-dependency-build-not-ready',[py,'tools/main-dependency-check.py','--require-build-ready'],2),
        ('agent-source-regression',[py,'tools/agent-backport-tests.py'],0),
        ('local-backport-source-closure',[py,'tools/local-backport-fdt-audit.py','--require-source-closure'],2),
    ])
    shell_files=['build-apelin.sh','scripts/apelin-build.sh','Packaging/MinisDevKit/postinst','Packaging/MinisDevKit/prerm','Packaging/MinisDevKit/postrm']
    commands.extend([
        ('templates',[py,'DevKit/Apelin/Extensions/Development/check-templates.py','--no-build'],0),
        ('shell-syntax',['sh','-n',*shell_files],0),
        ('shellcheck',['shellcheck',*shell_files],0),
        ('probe-syntax',['sh','-n','tools/probe-apelin-clt153.sh'],0),
        ('probe-shellcheck',['shellcheck','tools/probe-apelin-clt153.sh'],0),
        ('swift592-probe-syntax',['sh','-n','tools/probe-swift592.sh'],0),
        ('swift592-probe-shellcheck',['shellcheck','tools/probe-swift592.sh'],0),
        ('preflight-report',['sh','build-apelin.sh','--check','--json','--report',str(output/'apelin-preflight.json')],2),
        ('external-without-environment',['sh','scripts/apelin-build.sh','--json'],2),
        ('engine-plan',[py,'tools/devkit-build.py','--plan'],0),
        ('cache-plan',[py,'tools/devkit-cache-build.py','--plan'],0),
        ('native-plan',[py,'deps/apelin-native.py','--plan','--stage','ish','--stage','lame','--stage','rootfs'],0),
        ('ffmpeg-plan',[py,'deps/apelin-ffmpeg.py','--plan'],0),
        ('rclone-plan',[py,'deps/apelin-rclone.py','--plan'],0),
        ('compatibility-inspect',[py,'tools/minis-compatibility.py','--inspect'],0),
        ('read-only-inventory',[py,'tools/inspect-apelin-components.py'],0),
        ('source-closure-blockers',[py,'tools/devkit-source-requirements.py','--scope','all','--output',str(output/'source-closure.json')],2),
        ('main-catalog-consistency',[py,'tools/minis-source-catalog.py','--check-catalog','Packaging/MinisDevKit/main-source-catalog.json','--allow-partial','--output',str(output/'main-catalog-check.json')],0),
        ('main-lock-missing',[py,'tools/minis-source-catalog.py','--validate-lock','--output',str(output/'main-lock-check.json')],2),
        ('semantic-closure-incomplete',[py,'tools/minis-source-catalog.py','--require-closure','--output',str(output/'semantic-closure-check.json')],2),
    ])
    # External negative gate must not inherit an accidental Apelin environment.
    env=os.environ.copy();env['PYTHONDONTWRITEBYTECODE']='1'
    for key in ('APELIN_PROJECT_ROOT','APELIN_PACKAGE_DIR','APELIN_TOOLCHAIN_BIN','APELIN_BOOTSTRAP','APELIN_CONFIGURATION'):env.pop(key,None)
    checks=[]
    for name,argv,expected in commands:
        try:
            process=subprocess.run(argv,cwd=ROOT,env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=max(args.timeout,1200) if name=='resource' else args.timeout)
            raw=process.stdout+process.stderr;code=process.returncode;error=None
        except (OSError,subprocess.TimeoutExpired) as exc:
            code=None;error=type(exc).__name__+': '+str(exc);raw=error.encode()
        text=raw.decode(errors='replace');(output/(name+'.log')).write_bytes(raw)
        count=re.search(r'Ran (\d+) tests?',text)
        row={'name':name,'passed':code==expected,'exitCode':code,'expectedExit':expected,'tests':int(count[1]) if count else None,'log':name+'.log'}
        if error:row['error']=error
        checks.append(row);print(json.dumps(row,ensure_ascii=False),flush=True)
    try:
        closure=json.loads((output/'source-closure.json').read_text())
        lock=json.loads((output/'main-lock-check.json').read_text())
        semantic=json.loads((output/'semantic-closure-check.json').read_text())
        evidence_ok=bool(closure['blockers']) and not closure['buildReady'] and not lock['lockValidationPassed'] and not lock['sourceBuildReady'] and not semantic['sourceGraphComplete']
        evidence_error=None
    except (OSError,ValueError,KeyError,TypeError) as exc:
        evidence_ok=False;evidence_error=str(exc)
    checks.append({'name':'known-blocker-report-semantics','passed':evidence_ok,'tests':None,'error':evidence_error})
    inputs_after=source_inputs()
    checks.append({'name':'source-inputs-unchanged','passed':inputs_before['sha256']==inputs_after['sha256'],'tests':None,'beforeSHA256':inputs_before['sha256'],'afterSHA256':inputs_after['sha256']})
    (output/'SOURCE-INPUTS.json').write_text(json.dumps(inputs_before,ensure_ascii=False,indent=2)+'\n')
    report={
        'schemaVersion':1,'generatedAt':datetime.datetime.now(datetime.timezone.utc).isoformat(),
        'sourceInputSHA256':inputs_before['sha256'],'sourceInputFileCount':inputs_before['fileCount'],
        'scope':'portable source and build-driver gates, including native Mach-O fixtures; NOT complete iOS application compilation or device execution',
        'checks':checks,'passed':sum(row['passed'] for row in checks),'failed':sum(not row['passed'] for row in checks),
        'testCount':sum(row['tests'] or 0 for row in checks),
        'expectedNonzeroChecksAreNegativeGates':True,'fullIOSApplicationBuilt':False,
        'deviceInstallOrLaunchTested':False,'sourceBuildReadyOutOfBox':False,
        'remainingBlockers':['Swift5.9.2 with SDK17.2 basic UIKit/SwiftUI typecheck has user-reported screenshot success; complete application compilation/linking remains unverified','Full pinned source/dependency closure and native resource recipe not ready','Selected engine packages declare newer SwiftPM requirements','Full iSH, FFmpeg, rclone and engine builds on the target device unverified','iOS15 runtime port incomplete'],
    }
    (output/'TEST-RESULTS.json').write_text(json.dumps(report,ensure_ascii=False,indent=2)+'\n')
    print(json.dumps({'report':str(output/'TEST-RESULTS.json'),'passed':report['passed'],'failed':report['failed'],'testCount':report['testCount'],'fullIOSApplicationBuilt':False},ensure_ascii=False,indent=2))
    return 1 if report['failed'] else 0

if __name__=='__main__':raise SystemExit(main())
