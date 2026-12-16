#!/usr/bin/env python3
"""Run real upstream NIOCoreTests on a Swift >=6.1 host; legacy flag exercises port.
No stubs, substitute NIO module, manifest lowering or production package edits.
Swift 5.9 is intentionally refused until remaining NIO language ports are integrated.
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile
from pathlib import Path
BASE=Path(__file__).resolve().parent
ROOT=BASE.parents[2]
p=argparse.ArgumentParser(description=__doc__)
p.add_argument('--swift',default='swift')
p.add_argument('--branch',choices=['modern','legacy','both'],default='both')
args=p.parse_args()
compiler=shutil.which(args.swift)
if not compiler:
 print(json.dumps({'result':'blocked','reason':'Swift compiler not found','semantic_tests_executed':False})); sys.exit(78)
v=subprocess.run([compiler,'--version'],text=True,capture_output=True)
print(v.stdout,flush=True)
match=re.search(r'Swift version (\d+)\.(\d+)',v.stdout)
if not match or tuple(map(int,match.groups()))<(6,1):
 print('BLOCKED: NIO2.98 manifest/tools6.1 and other Swift6 syntax still need separate ports.'); sys.exit(78)
subprocess.run([sys.executable,str(BASE/'check.py')],check=True)
with tempfile.TemporaryDirectory(prefix='nio59-real-tests-') as tmp:
 tmp=Path(tmp)
 shutil.copytree(ROOT/'deps/agent-swift59/nm',tmp/'swift-nio',symlinks=True)
 for name in ['swift-collections','swift-atomics','swift-system']:
  shutil.copytree(ROOT/'deps/main-swift/src'/name,tmp/name,symlinks=True)
 for source in (BASE/'overlay').rglob('*.swift'):
  shutil.copyfile(source,tmp/'swift-nio'/source.relative_to(BASE/'overlay'))
 shutil.copyfile(BASE/'tests/NIOPort59RethrowsTests.swift',tmp/'swift-nio/Tests/NIOCoreTests/NIOPort59RethrowsTests.swift')
 env=os.environ.copy(); env['SWIFTCI_USE_LOCAL_DEPS']='1'
 branches=['modern','legacy'] if args.branch=='both' else [args.branch]
 for branch in branches:
  cmd=[compiler,'test','--package-path',str(tmp/'swift-nio'),'--scratch-path',str(tmp/('build-'+branch)),
       '--filter','NIOPort59RethrowsTests']
  if branch=='legacy': cmd+=['-Xswiftc','-DNIO_SWIFT59_RETHROWS']
  print('RUN '+branch+': '+' '.join(cmd),flush=True)
  result=subprocess.run(cmd,env=env)
  if result.returncode: sys.exit(result.returncode)
print('Real NIO tests passed on host toolchain. This is not Swift5.9 or iOS16 runtime acceptance.')
