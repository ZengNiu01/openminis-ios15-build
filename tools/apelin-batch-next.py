#!/usr/bin/env python3
"""Batch source compilation: continue independent tasks, block failed dependencies.
Reuses hash-bound accepted modules when available. Never signs/executes products.
"""
from pathlib import Path
import argparse,hashlib,importlib.util,json,os,plistlib,re,shutil,struct,subprocess,sys,tempfile
ROOT=Path(__file__).resolve().parents[1]
s=importlib.util.spec_from_file_location('native_direct',ROOT/'tools/devkit-direct-modules.py');D=importlib.util.module_from_spec(s);s.loader.exec_module(D)
PLAN=[('ApelinDiagnosticsCore','ApelinDiagnostics',[]),('ApelinCrashReport','ApelinDiagnostics',[]),('ApelinCrashSymbols','ApelinDiagnostics',['ApelinCrashReport']),('ApelinCrashBlame','ApelinDiagnostics',['ApelinCrashReport']),('ConfirmLoaded','ApelinDiagnostics',['ApelinDiagnosticsCore']),('ApelinToolExtension','ApelinToolHost',['ApelinToolCore']),('ApelinConsole','ApelinKit',['ApelinCore','ApelinProtocol'])]
def sha(p):
 digest=hashlib.sha256()
 with p.open('rb') as stream:
  for block in iter(lambda:stream.read(1024*1024),b''):digest.update(block)
 return digest.hexdigest()
def sources(root,name,package):
 paths=sorted((root/'DevKit/Apelin/Packages'/package/'Sources'/name).rglob('*.swift'))
 D.need(paths,'missing full production source module '+name)
 D.need(all(p.is_file() and not p.is_symlink() for p in paths),'unsafe source file')
 return [{'path':p.relative_to(root).as_posix(),'sha256':sha(p)} for p in paths]
def prior_modules(root=ROOT):
 roots={Path(tempfile.gettempdir()).resolve(),Path('/tmp').resolve()};candidates=[]
 for base in roots:
  for folder in base.glob('minis-acceptance.*'):
   p=folder/'direct-modules-report.json'
   if p.is_file():candidates.append(p)
 accepted={};evidence=[]
 for path in sorted(candidates,key=lambda p:p.stat().st_mtime,reverse=True):
  try:
   d=json.loads(path.read_text());D.need(d.get('allSelectedModulesCompiled') is True,'prior compilation incomplete')
   inv={r['name']:r for r in d['sourceInventory']}
   for row in d['modules']:
    name=row['name']
    if name in accepted:continue
    D.need(row['exitCode']==0,'failed prior module')
    src=inv[name];D.need(sources(root,name,src['package'])==src['sources'],'prior module source changed')
    outputs={Path(r['path']).name:r for r in row['outputs']};rec=outputs[name+'.swiftmodule'];p=Path(rec['path'])
    D.need(p.is_file() and not p.is_symlink() and sha(p)==rec['sha256'] and p.stat().st_size==rec['bytes'],'prior module artifact absent/changed')
    accepted[name]=p;evidence.append({'name':name,'report':str(path),'reportSHA256':sha(path),'moduleSHA256':rec['sha256']})
  except (ValueError,OSError,KeyError,TypeError):continue
 return accepted,evidence
def command(compiler,sdk,out,name,package,rows):
 return [str(compiler),'--driver-mode=swiftc','-swift-version','5','-target','arm64-apple-ios16.0','-sdk',str(sdk),'-package-name',package,'-parse-as-library','-whole-module-optimization','-Onone','-emit-module','-emit-module-path',str(out/'modules'/(name+'.swiftmodule')),'-emit-object','-module-name',name,'-module-cache-path',str(out/'module-cache'),'-I',str(out/'modules'),'-enable-upcoming-feature','ConciseMagicFile',*[str(ROOT/r['path']) for r in rows],'-o',str(out/'objects'/(name+'.o'))]
def run(a):
 out=a.output.resolve();D.need(not out.exists() and not out.is_relative_to(ROOT) and not ROOT.is_relative_to(out),'fresh output outside source required');out.mkdir(parents=True)
 report={'schemaVersion':1,'scope':'seven next production modules; independent tasks continue after errors','modules':[],'reusedModules':[],'allBatchModulesCompiled':False,'fullAgentBuilt':False,'fullApplicationBuilt':False,'productsExecuted':False}
 def save():(out/'batch-report.json').write_text(json.dumps(report,indent=2)+'\n')
 save()
 try:
  report['host']=D.native_ios_host();compiler=Path(a.swiftc).absolute();sdk=a.sdk.resolve();meta=plistlib.loads((sdk/'SDKSettings.plist').read_bytes());D.need(str(meta.get('CanonicalName','')).startswith('iphoneos'),'actual device SDK required')
  env={k:v for k,v in os.environ.items() if k in ('PATH','HOME','TMPDIR','LANG')};env['SDKROOT']=str(sdk)
  v=subprocess.run([str(compiler),'--driver-mode=swiftc','--version'],capture_output=True,text=True,env=env,timeout=20);report['compilerDescription']=v.stdout+v.stderr
  D.need(v.returncode==0 and re.search(r'Swift version 5\.9\.2(?:\s|$)',report['compilerDescription']),'exact Swift5.9.2 required')
  accepted,evidence=prior_modules();report['reusedModules']=evidence
  (out/'modules').mkdir();(out/'objects').mkdir()
  for name,p in accepted.items():
   q=out/'modules'/(name+'.swiftmodule');q.write_bytes(p.read_bytes());D.need(sha(q)==sha(p),'copy of prior module differs')
  available=set(accepted)
  for name,package,deps in PLAN:
   row={'name':name,'dependencies':deps,'attempted':False,'compiled':False};report['modules'].append(row)
   missing=[n for n in deps if n not in available]
   if missing:row['blockedBy']=missing;save();continue
   try:
    inv=sources(ROOT,name,package);row['sourceInventory']=inv;cmd=command(compiler,sdk,out,name,package,inv);row['argv']=cmd;row['attempted']=True;save()
    with (out/(name+'.log')).open('wb') as log:r=subprocess.run(cmd,stdout=log,stderr=subprocess.STDOUT,env=env,timeout=600)
    row['exitCode']=r.returncode;save()
    if r.returncode:continue
    outputs=[]
    for p in (out/'modules'/(name+'.swiftmodule'),out/'objects'/(name+'.o')):
     D.need(p.is_file() and not p.is_symlink() and p.stat().st_size>0,'compiler success without output');outputs.append({'name':p.name,'sha256':sha(p),'bytes':p.stat().st_size})
    h=(out/'objects'/(name+'.o')).read_bytes()[:16];D.need(len(h)==16 and struct.unpack('<IIII',h)[0:2]==(0xfeedfacf,0x100000c) and struct.unpack('<IIII',h)[3]==1,'not arm64 object')
    D.need(sources(ROOT,name,package)==inv,'production source changed during build');row.update(compiled=True,outputs=outputs);available.add(name)
   except (ValueError,OSError,subprocess.SubprocessError) as e:row['error']=str(e)
   save()
  report['allBatchModulesCompiled']=len(report['modules'])==len(PLAN) and all(r['compiled'] for r in report['modules']);save();return 0 if report['allBatchModulesCompiled'] else 2
 except (ValueError,OSError,KeyError,subprocess.SubprocessError) as e:report['error']=str(e);save();return 2
if __name__=='__main__':
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--swiftc',required=True);p.add_argument('--sdk',type=Path,required=True);p.add_argument('--output',type=Path,required=True);raise SystemExit(run(p.parse_args()))
