#!/usr/bin/env python3
"""Read-only cloud delivery wiring checks; no Mac compilation claim."""
from pathlib import Path
import argparse,ast,json,plistlib,subprocess,sys,xml.etree.ElementTree as ET
ROOT=Path(__file__).resolve().parents[1]
def validate(root):
 checks=[]
 def check(name,value):
  checks.append({'name':name,'passed':bool(value)})
 required=['.github/workflows/cloud-build.yml','scripts/cloud-build.sh','scripts/cloud-native.sh','scripts/cloud-prepare.py','scripts/cloud-package.py','src/ios/Minis.xcodeproj/project.pbxproj','src/ios/Minis.xcodeproj/xcshareddata/xcschemes/Minis.xcscheme','DevKit/Apelin/Apelin.xcodeproj/project.pbxproj','Packaging/MinisDevKit/profiles.json','deps/resources/alpine-rootfs.zip','deps/resources/RootfsPatch.bundle/manifest.plist']
 for rel in required:check('input:'+rel,(root/rel).is_file())
 for rel in ('scripts/cloud-build.sh','scripts/cloud-native.sh'):
  if (root/rel).is_file():
   proc=subprocess.run(['bash','-n',str(root/rel)],capture_output=True);check('bash-syntax:'+rel,proc.returncode==0)
 for rel in ('scripts/cloud-prepare.py','scripts/cloud-package.py'):
  if (root/rel).is_file():
   try:ast.parse((root/rel).read_text());ok=True
   except SyntaxError:ok=False
   check('python-syntax:'+rel,ok)
 workflow=(root/'.github/workflows/cloud-build.yml').read_text();coordinator=(root/'scripts/cloud-build.sh').read_text()
 check('manual-workflow-only','workflow_dispatch:' in workflow and '\n  push:' not in workflow and '\n  pull_request:' not in workflow)
 check('hosted-macos-runner', ("runs-on: ${{ inputs.runner || 'macos-26' }}" in workflow and 'options: [macos-26, macos-26-intel]' in workflow and 'default: macos-26' in workflow) and 'xcode-27' not in workflow)
 check('no-release-write-permission','contents: read' in workflow and 'contents: write' not in workflow)
 check('logs-upload-on-failure','if: always()' in workflow and 'cloud-output/logs/' in workflow)
 check('fail-fast-pipelines','set -euo pipefail' in coordinator)
 check('both-real-builds','-scheme Minis ' in coordinator and '-scheme MinisDevKitEngine ' in coordinator)
 check('no-phone-entry','apelin-acceptance.sh' not in coordinator and 'swiftc-5.9.2' not in coordinator)
 check('isolated-source-copy','--exclude cloud-output' in coordinator and 'cloud-prepare.py --root "$WORK"' in coordinator)
 check('no-auto-install','device-install' not in coordinator and 'ssh ' not in coordinator)
 check('no-reference-packager','Scripts/package-deb.sh' not in coordinator)
 try:ET.parse(root/'src/ios/Minis.xcodeproj/xcshareddata/xcschemes/Minis.xcscheme');ok=True
 except ET.ParseError:ok=False
 check('main-scheme-xml',ok)
 result={'kind':'cloud source wiring verification; no xcodebuild executed','checks':checks,'passed':sum(r['passed'] for r in checks),'failed':sum(not r['passed'] for r in checks),'macOSBuildExecuted':False,'deviceTested':False}
 return result
if __name__=='__main__':
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--root',type=Path,default=ROOT);p.add_argument('--output',type=Path);a=p.parse_args();r=validate(a.root)
 if a.output:a.output.write_text(json.dumps(r,indent=2)+'\n')
 print(json.dumps(r,indent=2));raise SystemExit(1 if r['failed'] else 0)
