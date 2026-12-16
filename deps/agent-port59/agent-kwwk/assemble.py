#!/usr/bin/env python3
"""Assemble full local source graph. Never edits originals or resolves remotely."""
from pathlib import Path
import argparse, json, os, shutil
from port import BASE, ROOT, load, sha, need, ledger
NIO=load(BASE.parent/'assemble-nio59.py','nio59_agent_assembly')

def assemble(output,apelin_kit=None,tool_host=None):
    output=Path(output).absolute()
    need(not output.exists(),'output must be a fresh directory')
    need(not output.is_relative_to(ROOT) and not ROOT.is_relative_to(output),'output must be outside source project')
    port=json.loads((BASE/'port.json').read_text())
    need(sha((ROOT/'tools/local-backport-fdt-transform.py').read_bytes())==port['transformerSHA256'],'transformer changed')
    for r in port['upstream']:
        src=ROOT/r['source']
        for rel,digest in port['sourceInventories'][r['identity']].items():
            need(sha((src/rel).read_bytes())==digest,'original changed '+r['identity']+'/'+rel)
    for r in port['changes']:
        p=BASE/'overlay'/r['package']/r['path'];need(sha(p.read_bytes())==r['overlaySHA256'],'overlay changed '+str(p))
        p=BASE/'patches'/r['package']/(r['path']+'.patch');need(sha(p.read_bytes())==r['patchSHA256'],'patch changed '+str(p))
    for rel in port['modernManifests']:
        package=rel.split('/')[0]
        original=next(r for r in port['upstream'] if r['identity']==package)
        need((BASE/'overlay'/rel).read_bytes()==(ROOT/original['source']/'Package.swift').read_bytes(),'modern manifest changed '+rel)
    allowed={r['package']+'/'+r['path'] for r in port['changes']}|set(port['modernManifests'])
    actual={str(p.relative_to(BASE/'overlay')) for p in (BASE/'overlay').rglob('*') if p.is_file()}
    need(actual==allowed,'extra or missing overlay file')
    nio=NIO.assemble(output)
    copied={}
    for r in port['upstream']:
        name=r['identity'];dest=output/name
        files,links=NIO.copy_source(ROOT/r['source'],dest)
        copied[name]={'files':files,'links':links,'version':r.get('version'),'revision':r['revision']}
        for p in (BASE/'overlay'/name).rglob('*'):
            if p.is_file():
                q=dest/p.relative_to(BASE/'overlay'/name);q.parent.mkdir(parents=True,exist_ok=True);q.write_bytes(p.read_bytes())
        lock=dest/'Package.resolved'
        if lock.exists():
            # Record original lock separately, never claim this local source graph
            # was resolved by editing the incompatible v3 lock.
            q=output/'provenance'/name/'Package.resolved';q.parent.mkdir(parents=True,exist_ok=True);q.write_bytes(lock.read_bytes());lock.unlink()
    catalog=json.loads((ROOT/'deps/agent-swift59/catalog.json').read_text())
    submodules=[]
    for pin in json.loads((ROOT/'deps/agent-swift59/supplemental-pins.json').read_text())['pins']:
        if pin['kind']!='gitSubmodule':continue
        r=next(r for r in catalog['packages'] if r['identity']==pin['identity'])
        inv=json.loads((ROOT/r['inventory']).read_text());src=ROOT/r['source']
        for rel,digest in inv.items():need(sha((src/rel).read_bytes())==digest,'submodule source changed '+rel)
        dest=output/pin['parent']/pin['mount_path']
        dest.mkdir(parents=True,exist_ok=True)
        NIO.copy_source(src,dest);submodules.append(pin)
    boundaries=[]
    for name,path,default in [('ApelinKit',apelin_kit,ROOT/'DevKit/Apelin/Packages/ApelinKit'),('ApelinToolHost',tool_host,ROOT/'DevKit/Apelin/Packages/ApelinToolHost')]:
        path=Path(path or default).resolve();need((path/'Package.swift').is_file(),'missing boundary '+name)
        # External packages are separately owned; use exactly the supplied tree.
        os.symlink(str(path),str(output/name),target_is_directory=True)
        boundaries.append({'name':name,'path':str(path),'manifestSHA256':sha((path/'Package.swift').read_bytes()),'mode':'read-only source reference; no compatibility assertion'})
    shutil.copytree(BASE/'verification',output/'AgentKWWK59Verification')
    manifests={str(p.relative_to(output)):sha(p.read_bytes()) for p in output.glob('*/Package*.swift')}
    report={'kind':'complete source assembly candidate','sourceAssemblyComplete':True,'swift59SemanticCompilationVerified':False,'swiftPMResolutionPerformed':False,'portSHA256':sha((BASE/'port.json').read_bytes()),'copied':copied,'submodules':submodules,'nioAssembly':nio,'externalBoundaries':boundaries,'manifestSHA256':manifests,'productionTargets':['ApelinAgent','ApelinAgentWorker','KWWKAuth','KWWKAI','KWWKAgent','KWWKMCP','Crypto','NIOHTTP2','NIOHPACK','NIOSSL'],'cliRetained':True,'originalTestsRetained':True,'testingMigrationComplete':False,'knownAdditionalScope':'KWWKCli/CLI keeps ArgumentParser1.8.2 typed throws; original Swift Testing tests require Swift6. Both are retained.'}
    (output/'agent-kwwk-assembly.json').write_text(json.dumps(report,indent=2)+'\n')
    print(json.dumps({'sourceAssemblyComplete':True,'output':str(output),'copiedPackages':len(copied),'submodules':len(submodules),'semanticCompilation':False}))
    return report
if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--output',type=Path,required=True);p.add_argument('--apelin-kit',type=Path);p.add_argument('--tool-host',type=Path);a=p.parse_args()
    try:assemble(a.output,a.apelin_kit,a.tool_host)
    except (ValueError,OSError,KeyError) as e:print(json.dumps({'sourceAssemblyComplete':False,'error':str(e)}));raise SystemExit(2)
