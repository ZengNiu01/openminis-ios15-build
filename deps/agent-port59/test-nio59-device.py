#!/usr/bin/env python3
"""Run real NIO source candidate tests with the selected Swift5.9.2 toolchain.
A separate wrapper selects production NIO modules and reviewed XCTest cases;
modern upstream test helpers do not silently become dependency build inputs.
No downloads, SDK installation, signing, app packaging or production edits.
"""
from pathlib import Path
import argparse,hashlib,importlib.util,json,os,re,shutil,subprocess,sys,tempfile
BASE=Path(__file__).resolve().parent
ROOT=BASE.parents[1]
def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--swift',default='swift');p.add_argument('--work',type=Path);p.add_argument('--report',type=Path,required=True);p.add_argument('--timeout',type=int,default=1200);a=p.parse_args()
 report={'schemaVersion':1,'semanticTestsExecuted':False,'semanticTestsPassed':False,'deviceRuntimeVerified':False,'completeAgentBuilt':False,'completeAppBuilt':False}
 def save():a.report.parent.mkdir(parents=True,exist_ok=True);a.report.write_text(json.dumps(report,indent=2)+'\n')
 save();tool=shutil.which(a.swift)
 if not tool:report['error']='Selected Swift driver not found; source assembly remains available';save();print(json.dumps(report));return 78
 v=subprocess.run([tool,'--version'],capture_output=True,text=True,timeout=20);text=v.stdout+v.stderr;match=re.search(r'Swift version (\d+\.\d+(?:\.\d+)?)',text)
 report['compilerVersion']=match[1] if match else None;report['compilerDescription']=text[:2000]
 if v.returncode or not match or match[1]!='5.9.2':report['error']='Exact Swift5.9.2 required for this acceptance profile';save();return 78
 help=subprocess.run([tool,'test','--help'],capture_output=True,text=True,timeout=20)
 if help.returncode or '--scratch-path' not in help.stdout:report['error']='Selected Swift driver has no usable SwiftPM test frontend';save();return 78
 work=a.work.absolute() if a.work else Path(tempfile.mkdtemp(prefix='nio59-device-'))/'build'
 if work.exists():report['error']='Work directory must be fresh';save();return 2
 if work.is_relative_to(ROOT):report['error']='Work directory overlaps original source';save();return 2
 spec=importlib.util.spec_from_file_location('nio_source_assembler',BASE/'assemble-nio59.py');m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);assembly=m.assemble(work)
 wrapper=work/'Acceptance';tests=wrapper/'Tests/NIO59Acceptance';tests.mkdir(parents=True)
 (wrapper/'Package.swift').write_text('''// swift-tools-version:5.9
import PackageDescription
let package = Package(name: "NIO59Acceptance", platforms: [.iOS(.v16), .macOS(.v13)], dependencies: [.package(path: "../swift-nio")], targets: [.testTarget(name: "NIO59Acceptance", dependencies: [.product(name: "NIOCore", package: "swift-nio"), .product(name: "NIOEmbedded", package: "swift-nio"), .product(name: "NIOPosix", package: "swift-nio")])], swiftLanguageVersions: [.v5])
''')
 source=BASE/'nio-core/tests/NIOPort59RethrowsTests.swift';shutil.copyfile(source,tests/source.name)
 report['testSourceSHA256']=hashlib.sha256(source.read_bytes()).hexdigest();report['assembly']=assembly;report['work']=str(work)
 argv=[tool,'test','--package-path',str(wrapper),'--scratch-path',str(work/'scratch'),'-Xswiftc','-DNIO_SWIFT59_RETHROWS']
 env={k:v for k,v in os.environ.items() if k in ('PATH','HOME','TMPDIR','LANG','SDKROOT','DEVELOPER_DIR')};env.update(GIT_ALLOW_PROTOCOL='file',GIT_TERMINAL_PROMPT='0')
 report['argv']=argv;report['semanticTestsExecuted']=True;save()
 try:
  with (work/'swift-tests.log').open('wb') as log:r=subprocess.run(argv,stdout=log,stderr=subprocess.STDOUT,env=env,timeout=a.timeout)
  report['exitCode']=r.returncode;report['semanticTestsPassed']=r.returncode==0
 except (OSError,subprocess.TimeoutExpired) as e:report['error']=str(e);report['exitCode']=None
 save();print(json.dumps(report,indent=2));return 0 if report['semanticTestsPassed'] else 2
if __name__=='__main__':raise SystemExit(main())
