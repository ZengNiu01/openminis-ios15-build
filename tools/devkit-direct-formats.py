#!/usr/bin/env python3
"""Next real production modules + unsigned link checks. Never runs products."""
from pathlib import Path
import argparse,hashlib,importlib.util,json,os,subprocess,sys
ROOT=Path(__file__).resolve().parents[1]
s=importlib.util.spec_from_file_location('direct_production',ROOT/'tools/devkit-direct-modules.py');D=importlib.util.module_from_spec(s);s.loader.exec_module(D)
D.MODULES=[('ApelinMachO','ApelinFormats',[]),('ApelinDebian','ApelinFormats',[]),('ApelinCodeSign','ApelinFormats',[])]
def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--swiftc',required=True);p.add_argument('--sdk',required=True,type=Path);p.add_argument('--output',required=True,type=Path);p.add_argument('--report',required=True,type=Path);p.add_argument('--plan',action='store_true');a=p.parse_args()
 a.root=ROOT;a.target='arm64-apple-ios16.0';a.resource_dir=None
 # Reuse the already-device-verified module compiler with new explicit members.
 code=D.run(a)
 report=json.loads(a.report.read_text());report['scope']='three ApelinFormats production modules plus unsigned linkage checks';report['links']=[];report['allSelectedModulesLinked']=False;report['productsExecuted']=False
 def save():a.report.write_text(json.dumps(report,indent=2)+'\n')
 save()
 if code or a.plan:return code
 try:
  compiler=report['commands'][0][0];out=a.output.absolute();env={k:v for k,v in os.environ.items() if k in ('PATH','HOME','TMPDIR','LANG')};env['SDKROOT']=str(a.sdk.resolve())
  for row in report['modules']:
   name=row['name'];src=out/(name+'-linkcheck.swift');product=out/(name+'-linkcheck');log=out/(name+'-link.log')
   src.write_text('import '+name+'\nprint("production object linkage check")\n')
   cmd=[compiler,'--driver-mode=swiftc','-swift-version','5','-target',a.target,'-sdk',str(a.sdk.resolve()),'-I',str(out/'modules'),str(src),str(out/'objects'/(name+'.o')),'-Xlinker','-no_adhoc_codesign','-o',str(product)]
   record={'name':name,'argv':cmd,'attempted':True,'linked':False};report['links'].append(record);save()
   with log.open('wb') as f:r=subprocess.run(cmd,stdout=f,stderr=subprocess.STDOUT,env=env,timeout=900)
   record['exitCode']=r.returncode;record['log']=str(log);save();D.need(r.returncode==0,'unsigned link failed: '+name)
   D.need(product.is_file() and not product.is_symlink(),'linker returned no product');h=product.read_bytes()[:16]
   D.need(h[:4]==bytes.fromhex('cffaedfe') and int.from_bytes(h[4:8],'little')==0x100000c and int.from_bytes(h[12:16],'little')==2,'expected arm64 MH_EXECUTE')
   record.update(linked=True,bytes=product.stat().st_size,sha256=D.sha(product));save()
  D.need(D.inventory(ROOT)==report['sourceInventory'],'source changed during linking')
  report['allSelectedModulesLinked']=True;save();print(json.dumps({'formatsCompiled':True,'formatsLinked':True,'productsExecuted':False,'fullApplicationBuilt':False}));return 0
 except (OSError,ValueError,subprocess.SubprocessError) as e:report['linkError']=str(e);save();print(str(e));return 2
if __name__=='__main__':raise SystemExit(main())
