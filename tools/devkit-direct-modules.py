#!/usr/bin/env python3
"""Compile five real system-only production modules directly, without SwiftPM.
Partial dependency producer, not a complete Agent/App build or reusable cache.
No downloads, signing, installation, generated stubs or source mutation.
"""
import argparse,hashlib,json,os,plistlib,re,shutil,subprocess,sys
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
MODULES=[('ApelinCore','ApelinKit',[]),('ApelinProtocol','ApelinKit',['ApelinCore']),('ApelinProject','ApelinKit',['ApelinCore','ApelinProtocol']),('ApelinToolCore','ApelinToolHost',[]),('ApelinToolHost','ApelinToolHost',['ApelinToolCore'])]
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def need(v,msg):
 if not v:raise ValueError(msg)
def inventory(root):
 rows=[]
 for name,package,deps in MODULES:
  source=root/'DevKit/Apelin/Packages'/package/'Sources'/name
  files=sorted(source.rglob('*.swift'))
  need(files,'missing production sources: '+name)
  for p in files:need(p.is_file() and not p.is_symlink(),'unsafe source: '+str(p))
  rows.append({'name':name,'package':package,'dependencies':deps,'sources':[{'path':p.relative_to(root).as_posix(),'sha256':sha(p)} for p in files]})
 return rows
def native_ios_host():
 uname=os.uname()
 evidence={'pythonPlatform':sys.platform,'system':uname.sysname,'machine':uname.machine}
 need(uname.sysname=='Darwin' and sys.platform in ('darwin','ios'),'native Darwin iOS Python required')
 host=plistlib.loads(Path('/System/Library/CoreServices/SystemVersion.plist').read_bytes())
 evidence.update(productName=host.get('ProductName'),productVersion=host.get('ProductVersion'))
 need(host.get('ProductName') in ('iPhone OS','iOS','iPadOS'),'execution requires iPhone/iPad host')
 # Native iOS uname commonly reports a hardware identifier (iPhone14,3),
 # not an ISA string. Keep the Darwin + actual mobile OS checks mandatory.
 need(uname.machine in ('arm64','arm64e','aarch64') or re.fullmatch(r'(?:iPhone|iPad)\d+,\d+',uname.machine),'unrecognized native iOS hardware identifier')
 return evidence

def run(args):
 root=args.root.resolve();out=args.output.absolute();report={'schemaVersion':1,'scope':'five system-only production modules, direct swiftc; partial engine dependency closure','modules':[],'compilationAttempted':False,'allSelectedModulesCompiled':False,'completeAgentBuilt':False,'completeAppBuilt':False,'swiftPMUsed':False}
 def save():
  args.report.parent.mkdir(parents=True,exist_ok=True);args.report.write_text(json.dumps(report,indent=2)+'\n')
 try:
  need(not args.report.resolve().is_relative_to(root),'report overlaps original source')
  need(not out.resolve().is_relative_to(root) and not root.is_relative_to(out.resolve()),'output overlaps original source')
  need(not args.report.resolve().is_relative_to(out.resolve()),'report must be outside output')
  save();rows=inventory(root);report['sourceInventory']=rows
  compiler=shutil.which(args.swiftc);need(compiler,'selected swiftc missing')
  sdk=args.sdk.resolve();need((sdk/'SDKSettings.plist').is_file(),'actual selected iPhoneOS SDK required')
  settings=plistlib.loads((sdk/'SDKSettings.plist').read_bytes());need(str(settings.get('CanonicalName','')).startswith('iphoneos'),'not an iPhoneOS SDK')
  need(re.fullmatch(r'arm64-apple-ios16\.\d+(?:\.\d+)?',args.target),'unreviewed device target')
  commands=[]
  for row in rows:
   name=row['name'];cmd=[compiler,'--driver-mode=swiftc','-swift-version','5','-target',args.target,'-sdk',str(sdk),'-package-name',row['package'],'-parse-as-library','-whole-module-optimization','-Onone','-emit-module','-emit-module-path',str(out/'modules'/(name+'.swiftmodule')),'-emit-object','-module-name',name,'-module-cache-path',str(out/'module-cache'),'-I',str(out/'modules'),'-enable-upcoming-feature','ConciseMagicFile',*[str(root/r['path']) for r in row['sources']],'-o',str(out/'objects'/(name+'.o'))]
   if args.resource_dir:cmd[2:2]=['-resource-dir',str(args.resource_dir.resolve())]
   commands.append((row,cmd))
  report['commands']=[cmd for _,cmd in commands]
  if args.plan:report['mode']='plan-only';save();print(json.dumps(report,indent=2));return 0
  report['host']=native_ios_host()
  save()
  need(not out.exists(),'fresh output required')
  env={k:v for k,v in os.environ.items() if k in ('PATH','HOME','TMPDIR','LANG')};env['SDKROOT']=str(sdk)
  v=subprocess.run([compiler,'--driver-mode=swiftc','--version'],capture_output=True,text=True,env=env,timeout=20);report['compilerDescription']=v.stdout+v.stderr
  need(v.returncode==0 and re.search(r'Swift version 5\.9\.2(?:\s|$)',report['compilerDescription']),'exact Swift5.9.2 required')
  out.mkdir(parents=True);(out/'modules').mkdir();(out/'objects').mkdir()
  for row,cmd in commands:
   report['compilationAttempted']=True;save();log=out/(row['name']+'.log')
   with log.open('wb') as stream:p=subprocess.run(cmd,stdout=stream,stderr=subprocess.STDOUT,env=env,timeout=900)
   result={'name':row['name'],'exitCode':p.returncode,'log':str(log),'outputs':[]};report['modules'].append(result);save()
   need(p.returncode==0,'production module compilation failed: '+row['name'])
   for f in [out/'modules'/(row['name']+'.swiftmodule'),out/'objects'/(row['name']+'.o')]:
    need(f.is_file() and not f.is_symlink() and f.stat().st_size>0,'compiler success without real output')
    result['outputs'].append({'path':str(f),'sha256':sha(f),'bytes':f.stat().st_size})
   obj=out/'objects'/(row['name']+'.o');head=obj.read_bytes()[:16]
   need(head[:4]==bytes.fromhex('cffaedfe') and int.from_bytes(head[4:8],'little')==0x100000c and int.from_bytes(head[12:16],'little')==1,'expected actual arm64 Mach-O object')
   save()
  need(inventory(root)==rows,'production source inputs changed during compilation')
  report['allSelectedModulesCompiled']=True;save();print(json.dumps(report,indent=2));return 0
 except (ValueError,OSError,subprocess.SubprocessError,plistlib.InvalidFileException) as exc:
  report['error']=str(exc);save();print(json.dumps(report,indent=2));return 2
if __name__=='__main__':
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--root',type=Path,default=ROOT);p.add_argument('--swiftc',required=True);p.add_argument('--sdk',type=Path,required=True);p.add_argument('--resource-dir',type=Path);p.add_argument('--target',default='arm64-apple-ios16.0');p.add_argument('--output',type=Path,required=True);p.add_argument('--report',type=Path,required=True);p.add_argument('--plan',action='store_true');raise SystemExit(run(p.parse_args()))
