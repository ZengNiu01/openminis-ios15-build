#!/usr/bin/env python3
"""Reuse hash-bound device objects, explicitly pass SDK link roots, never execute.
No source recompilation, signing, installation, SDK edits or library fabrication.
"""
import argparse,hashlib,json,os,plistlib,re,shutil,struct,subprocess,sys,tempfile
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
NAMES=['ApelinMachO','ApelinDebian','ApelinCodeSign']
def need(v,msg):
 if not v:raise ValueError(msg)
def sha(p):
 digest=hashlib.sha256()
 with p.open('rb') as stream:
  for block in iter(lambda:stream.read(1024*1024),b''):digest.update(block)
 return digest.hexdigest()
def inspect(p):
 r={'path':str(p),'exists':p.exists(),'symlink':p.is_symlink()}
 if p.is_symlink():
  try:r['linkTarget']=os.readlink(p)
  except OSError as e:r['readlinkError']=str(e)
 if p.is_file():r.update(bytes=p.stat().st_size,sha256=sha(p))
 return r
def validate_previous(path,root=ROOT):
 d=json.loads(path.read_text())
 need(d.get('schemaVersion')==1 and d.get('compilationAttempted') is True and d.get('allSelectedModulesCompiled') is True,'previous report does not establish actual compilation')
 need([r['name'] for r in d['modules']]==NAMES,'previous report must contain exactly the three formats modules')
 need([r['name'] for r in d['sourceInventory']]==NAMES,'source module coverage mismatch')
 for row in d['sourceInventory']:
  source=root/'DevKit/Apelin/Packages/ApelinFormats/Sources'/row['name']
  actual={p.relative_to(root).as_posix() for p in source.rglob('*.swift')}
  need(actual=={r['path'] for r in row['sources']},'production source membership changed')
  for f in row['sources']:
   rel=Path(f['path']);need(not rel.is_absolute() and '..' not in rel.parts,'unsafe source record')
   need(sha(root/rel)==f['sha256'],'production source changed: '+rel.name)
 outputs={}
 for row in d['modules']:
  need(row['exitCode']==0 and len(row['outputs'])==2,'incomplete previous module')
  for f in row['outputs']:
   p=Path(f['path']);need(p.is_file() and not p.is_symlink(),'previous compiler output no longer available: '+p.name)
   need(p.stat().st_size==f['bytes'] and sha(p)==f['sha256'],'previous output changed: '+p.name)
   outputs[p.name]=p
  obj=outputs[row['name']+'.o'];h=obj.read_bytes()[:16]
  need(len(h)==16 and struct.unpack('<IIII',h)[0:2]==(0xfeedfacf,0x100000c) and struct.unpack('<IIII',h)[3]==1,'invalid original arm64 object')
 return d,outputs

def discover_previous():
 # Search only this workflow's device temporary directories, not the device.
 roots={Path(tempfile.gettempdir()).resolve(),Path('/tmp').resolve()};candidates=[]
 for root in roots:
  for folder in root.glob('minis-formats.*'):
   for p in (folder/'formats-report.json',folder/'logs/formats-report.json'):
    if p.is_file():
     try:
      d=json.loads(p.read_text())
      if d.get('allSelectedModulesCompiled') is True and [r['name'] for r in d.get('modules',[])]==NAMES:candidates.append(p)
     except (OSError,ValueError,KeyError):pass
 need(candidates,'No compiled formats report in workflow temporary directories. Set FORMATS_PREVIOUS_REPORT to the retained formats-report.json path.')
 return max(candidates,key=lambda p:p.stat().st_mtime)

def link_command(compiler,sdk,modules,source,obj,product,resource_dir=None,library_dirs=()):
 cmd=[str(compiler),'--driver-mode=swiftc','-v','-swift-version','5','-target','arm64-apple-ios16.0','-sdk',str(sdk),'-I',str(modules),'-L',str(sdk/'usr/lib'),'-F',str(sdk/'System/Library/Frameworks'),'-Xlinker','-syslibroot','-Xlinker',str(sdk)]
 if resource_dir:cmd+=['-resource-dir',str(resource_dir)]
 for directory in library_dirs:cmd+=['-L',str(directory)]
 return cmd+[str(source),str(obj),'-Xlinker','-no_adhoc_codesign','-o',str(product)]

def cwd_sdk_command(cmd):
 # The frontend keeps its verified absolute SDK. The linker receives paths
 # relative to an inherited working directory, avoiding absolute /rootfs
 # translation differences between Python/Swift and Apelin's linker process.
 cmd=list(cmd)
 positions=[i for i,x in enumerate(cmd) if x=='-syslibroot']
 need(len(positions)==1,'expected one explicit linker SDK root')
 i=positions[0];cmd[i+2]='.'
 for flag,value in (('-L','usr/lib'),('-F','System/Library/Frameworks')):
  i=cmd.index(flag);cmd[i+1]=value
 return cmd

def run(a):
 out=a.output.resolve();need(not out.exists() and not out.is_relative_to(ROOT) and not ROOT.is_relative_to(out),'fresh output outside project required');out.mkdir(parents=True)
 report={'schemaVersion':1,'sourceRecompiled':False,'allSelectedModulesLinked':False,'productsExecuted':False,'signed':False,'installed':False,'completeAppBuilt':False,'links':[]}
 def save():(out/'relink-report.json').write_text(json.dumps(report,indent=2)+'\n')
 save()
 try:
  need(os.uname().sysname=='Darwin' and sys.platform in ('darwin','ios'),'native iOS host required')
  mobile=plistlib.loads(Path('/System/Library/CoreServices/SystemVersion.plist').read_bytes())
  need(mobile.get('ProductName') in ('iPhone OS','iOS','iPadOS'),'iPhone/iPad host required')
  previous=a.previous.resolve() if a.previous else discover_previous();d,outputs=validate_previous(previous)
  report.update(previousReport=str(previous),previousReportSHA256=sha(previous),host={'machine':os.uname().machine,'productName':mobile.get('ProductName'),'productVersion':mobile.get('ProductVersion')})
  compiler=Path(a.swiftc or d['commands'][0][0]).absolute();need(compiler.is_file() and os.access(compiler,os.X_OK),'previous Swift compiler missing')
  need(str(compiler)==d['commands'][0][0],'compiler path differs from original compile; use original compiler')
  sdk=Path(a.sdk).resolve();meta=plistlib.loads((sdk/'SDKSettings.plist').read_bytes());need(str(meta.get('CanonicalName','')).startswith('iphoneos'),'selected device SDK required')
  oldcmd=d['commands'][0];need(sdk==Path(oldcmd[oldcmd.index('-sdk')+1]).resolve(),'selected SDK differs from compiled object SDK')
  env={k:v for k,v in os.environ.items() if k in ('PATH','HOME','TMPDIR','LANG')};env['SDKROOT']=str(sdk)
  version=subprocess.run([str(compiler),'--driver-mode=swiftc','--version'],capture_output=True,text=True,env=env,timeout=20)
  need(version.returncode==0 and version.stdout.strip()==d['compilerDescription'].strip(),'compiler version differs from original compilation')
  report['compiler']=inspect(compiler);report['sdkRoot']=str(sdk)
  report['sdkInputs']=[inspect(sdk/p) for p in ('usr/lib/libobjc.tbd','usr/lib/libSystem.tbd','usr/lib/libSystem.B.tbd','usr/lib/swift','System/Library/Frameworks/Foundation.framework/Foundation.tbd','System/Library/Frameworks/CryptoKit.framework/CryptoKit.tbd')]
  # Ask the actual driver for its resource paths; do not invent runtime libs.
  target=subprocess.run([str(compiler),'--driver-mode=swiftc','-print-target-info','-target','arm64-apple-ios16.0','-sdk',str(sdk)],capture_output=True,text=True,env=env,timeout=30)
  (out/'target-info.log').write_text(target.stdout+target.stderr);report['targetInfoExitCode']=target.returncode
  runtime_paths=[]
  if target.returncode==0:
   try:
    info=json.loads(target.stdout);report['targetInfo']=info
    for value in info.get('paths',{}).get('runtimeLibraryPaths',[]):
     p=Path(value)
     if p.is_dir():runtime_paths.append(p)
   except ValueError:report['targetInfoParseError']=True
  # The driver may embed unprefixed Procursus paths. Record exact relocated
  # alternatives under its own bootstrap; use only existing directories.
  pathtext=str(compiler);bootstrap=pathtext.split('/usr/',1)[0] if '/usr/' in pathtext else ''
  candidates=[]
  for p in (compiler.parent.parent/'lib/swift/iphoneos',compiler.resolve().parent.parent/'lib/swift/iphoneos'):
   candidates.append(p)
  if bootstrap:
   candidates += [Path(bootstrap)/'usr/lib/llvm-16/lib/swift/iphoneos',Path(bootstrap)/'usr/lib/swift']
  report['runtimeCandidates']=[inspect(p) for p in candidates]
  for p in candidates:
   if p.is_dir() and p not in runtime_paths:runtime_paths.append(p)
  resource=a.resource_dir.resolve() if a.resource_dir else None
  if resource:need(resource.is_dir() and (resource/'shims').is_dir(),'resource override must contain compiler shims')
  report['explicitRuntimeLibraryDirs']=[str(p) for p in runtime_paths];save()
  for name in NAMES:
   src=out/(name+'-linkcheck.swift');src.write_text('import '+name+'\nprint("production object linkage check")\n')
   product=out/(name+'-linkcheck');modules=outputs[name+'.swiftmodule'].parent
   cmd=cwd_sdk_command(link_command(compiler,sdk,modules,src,outputs[name+'.o'],product,resource,runtime_paths))
   record={'name':name,'argv':cmd,'workingDirectory':str(sdk),'sdkPathMode':'verified-sdk-cwd-relative-linker-paths','attempted':True,'linked':False};report['links'].append(record);save()
   with (out/(name+'-link.log')).open('wb') as log:r=subprocess.run(cmd,cwd=sdk,stdout=log,stderr=subprocess.STDOUT,env=env,timeout=300)
   record['exitCode']=r.returncode;save()
   # Keep independent diagnostics for all three modules even if one fails.
   if r.returncode:continue
   need(product.is_file() and not product.is_symlink(),'linker success without executable');h=product.read_bytes()[:16]
   need(len(h)==16 and struct.unpack('<IIII',h)[0:2]==(0xfeedfacf,0x100000c) and struct.unpack('<IIII',h)[3]==2,'expected arm64 executable')
   record.update(linked=True,bytes=product.stat().st_size,sha256=sha(product));save()
  validate_previous(previous)
  report['allSelectedModulesLinked']=all(r['linked'] for r in report['links']) and len(report['links'])==3;save();return 0 if report['allSelectedModulesLinked'] else 2
 except (ValueError,OSError,KeyError,subprocess.SubprocessError) as e:report['error']=str(e);save();print(str(e));return 2
if __name__=='__main__':
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--previous',type=Path);p.add_argument('--swiftc');p.add_argument('--sdk',type=Path,required=True);p.add_argument('--resource-dir',type=Path);p.add_argument('--output',type=Path,required=True);a=p.parse_args();raise SystemExit(run(a))
