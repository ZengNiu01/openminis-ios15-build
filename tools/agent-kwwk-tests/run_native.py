#!/usr/bin/env python3
"""Run real Swift5.9 commands, preserving failures. Exit78 means not executed."""
from pathlib import Path
import argparse,json,os,shutil,subprocess,re,sys

def run(args):
    out=Path(args.assembled).resolve();exe=shutil.which(args.swift)
    report={'semanticCompilationExecuted':False,'swift59SemanticCompilationVerified':False,'testExecutionPerformed':False,'commands':[]}
    if not exe:
        report['blocked']='Swift compiler not found: '+args.swift
        print(json.dumps(report));return 78
    version=subprocess.run([exe,'--driver-mode=swift','--version'],capture_output=True,text=True,timeout=20)
    report['swiftVersion']=version.stdout+version.stderr
    if version.returncode or not re.search(r'Swift version 5\.9\.2(?:\s|$)',report['swiftVersion']):
        report['blocked']='Runner requires real Swift5.9, refusing a different compiler'
        print(json.dumps(report));return 78
    if not (out/'agent-kwwk-assembly.json').exists():
        report['blocked']='Missing complete source assembly provenance'
        print(json.dumps(report));return 78
    builder=shutil.which(getattr(args,'swift_build',None) or 'swift-build')
    if not builder:
        report['blocked']='Independent SwiftPM swift-build executable not found; compiler driver is not a package manager'
        print(json.dumps(report));return 78
    probe=subprocess.run([builder,'--help'],capture_output=True,text=True,timeout=20)
    if probe.returncode or '--package-path' not in probe.stdout or '--target' not in probe.stdout:
        report['blocked']='Selected swift-build does not expose required SwiftPM build options'
        report['swiftPMHelp']=probe.stdout+probe.stderr
        print(json.dumps(report));return 78
    logs=out/'native-agent-kwwk59';logs.mkdir(exist_ok=True)
    common=[]
    if args.sdk:common+=['--sdk',str(args.sdk)]
    if args.triple:common+=['--triple',args.triple]
    env={k:v for k,v in os.environ.items() if k in ('PATH','HOME','TMPDIR','LANG','SDKROOT','DEVELOPER_DIR')}
    env.update({'GIT_ALLOW_PROTOCOL':'file','GIT_TERMINAL_PROMPT':'0'})
    if getattr(args,'swiftc',None):env['SWIFT_EXEC']=str(Path(args.swiftc).absolute())
    code=0
    for package,target in [('ApelinAgent','ApelinAgent'),('ApelinAgent','ApelinAgentWorker'),('kwwk','KWWKAuth'),('kwwk','KWWKAI'),('kwwk','KWWKAgent'),('kwwk','KWWKMCP')]:
        cmd=[builder,'--package-path',str(out/package),'--target',target,*common,'-Xswiftc','-strict-concurrency=complete']
        report['semanticCompilationExecuted']=True
        result=subprocess.run(cmd,capture_output=True,text=True,env=env,timeout=1800)
        log=logs/(package+'-'+target+'.log');log.write_text(result.stdout+result.stderr)
        report['commands'].append({'argv':cmd,'exitCode':result.returncode,'log':str(log)})
        if result.returncode:code=result.returncode;break
    report['swift59SemanticCompilationVerified']=code==0
    if args.run_tests and code==0:
        if args.triple:
            report['testsBlocked']='Cross-built iOS XCTest must execute via a real device test host; host swift test is not a device runner'
            code=78
        else:
            tester=shutil.which('swift-test')
            if not tester:
                report['testsBlocked']='Independent SwiftPM swift-test executable not found'
                report['exitCode']=78
                (logs/'result.json').write_text(json.dumps(report,indent=2)+'\n')
                print(json.dumps(report,indent=2));return 78
            cmd=[tester,'--package-path',str(out/'AgentKWWK59Verification')]
            result=subprocess.run(cmd,capture_output=True,text=True,env=env,timeout=1800)
            log=logs/'production-regression-tests.log';log.write_text(result.stdout+result.stderr)
            report['testExecutionPerformed']=True
            report['commands'].append({'argv':cmd,'exitCode':result.returncode,'log':str(log)})
            code=result.returncode
    report['exitCode']=code
    (logs/'result.json').write_text(json.dumps(report,indent=2)+'\n')
    print(json.dumps(report,indent=2));return code
if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--assembled',type=Path,required=True);p.add_argument('--swift',default='swift');p.add_argument('--swift-build');p.add_argument('--swiftc');p.add_argument('--sdk',type=Path);p.add_argument('--triple');p.add_argument('--run-tests',action='store_true');a=p.parse_args();sys.exit(run(a))
