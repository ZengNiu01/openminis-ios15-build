#!/usr/bin/env python3
"""Hash-bound complete source overlays; source candidates, never a typechecker."""
from pathlib import Path
import importlib.util, hashlib, json, re, difflib, argparse, os
BASE=Path(__file__).resolve().parent
ROOT=BASE.parents[2]

def load(path,name):
    s=importlib.util.spec_from_file_location(name,path);m=importlib.util.module_from_spec(s);s.loader.exec_module(m);return m
FDT=None
def transformer():
    global FDT
    if FDT is None:FDT=load(ROOT/'tools/local-backport-fdt-transform.py','fdt_agent59')
    return FDT
def sha(data):return hashlib.sha256(data).hexdigest()
def need(ok,msg):
    if not ok:raise ValueError(msg)
def write(path,data):
    path.parent.mkdir(parents=True,exist_ok=True);path.write_bytes(data)
def ledger(src):
    return {str(p.relative_to(src)):sha(p.read_bytes()) for p in sorted(src.rglob('*')) if p.is_file() and not p.is_symlink() and not any(x in p.parts for x in ('.git','.build','__pycache__'))}
def verified_sources():
    catalog=json.loads((ROOT/'deps/agent-swift59/catalog.json').read_text())
    wanted=('kwwk','swift-crypto','swift-nio-http2','swift-nio-ssl','swift-argument-parser','swift-asn1','swift-certificates','cstb','libwebp','libpng','zlib')
    rows={r['identity']:r for r in catalog['packages'] if r['identity'] in wanted}
    for name,r in rows.items():
        src=ROOT/r['source']; inv=json.loads((ROOT/r['inventory']).read_text())
        need(sha((ROOT/r['inventory']).read_bytes())==r['inventory_sha256'],'inventory mismatch '+name)
        for rel,digest in inv.items():need(sha((src/rel).read_bytes())==digest,'source mismatch '+name+'/'+rel)
        r['files']=inv
    src=ROOT/'DevKit/Apelin/Packages/ApelinAgent'
    inv=json.loads((ROOT/'deps/agent-swift59/evidence/ApelinAgent-owned-files.json').read_text())
    for rel,digest in inv.items():need(sha((src/rel).read_bytes())==digest,'original Agent mismatch '+rel)
    rows['ApelinAgent']={'identity':'ApelinAgent','source':str(src.relative_to(ROOT)),'revision':'ApelinAgent-owned-files.json hash-bound snapshot','files':ledger(src)}
    return rows

def commas(data):return transformer().strip_call_commas(data)

def manifest(data,name):
    FDT=transformer()
    text=data.decode();text=re.sub(r'^// swift-tools-version: ?[0-9.]+','// swift-tools-version: 5.9',text,count=1)
    text=text.replace('swiftLanguageModes: [.v6]','swiftLanguageVersions: [.v5]')
    # New platform names are kept for modern manifest consumers; custom names
    # make the same conditional target dependencies expressible with tools 5.9.
    text=text.replace('Platform.android','Platform.custom("android")').replace('Platform.openbsd','Platform.custom("openbsd")')
    if name=='zlib':
        # PackageDescription5.9 has no contextual .android enum case. Preserve
        # the platform condition under its original string identity.
        text=text.replace('.linux, .android, .macCatalyst','.linux, .custom("android"), .macCatalyst')
    text=text.replace('        settings.append(.enableUpcomingFeature("MemberImportVisibility"))','        #if compiler(>=6.0)\n        settings.append(.enableUpcomingFeature("MemberImportVisibility"))\n        #endif')
    # Local exact sources replace package calls only. Target dependencies,
    # platform conditions, resources and every product remain intact.
    data=text.encode();edits=[]
    root=FDT.PARSER.parse(data).root_node
    for n in FDT.nodes(root):
        if n.type!='call_expression':continue
        raw=data[n.start_byte:n.end_byte].decode()
        if not raw.startswith('.package(') or 'url:' not in raw:continue
        match=re.search(r'url:\s*"https://github.com/[^/]+/([^\"]+)"',raw)
        if not match:continue
        identity=match.group(1).removesuffix('.git')
        identity={'Cstb':'cstb'}.get(identity,identity)
        edits.append((n.start_byte,n.end_byte,'.package(path: "../'+identity+'")'))
    data=FDT.edits_apply(data,edits)
    data,count=commas(data)
    return data,{'local_package_calls':len(edits),'trailing_commas':count}

def ssl_guard(data):
    # This is an isolation annotation on immutable BoringSSL method-table
    # pointers, not a lock or an ownership contract. Preserve declaration body.
    # Older Swift already treats these globals as nonisolated. Do not touch
    # actors, Sendable annotations or the actual C callback table construction.
    lines=data.decode().splitlines(keepends=True);out=[];count=0;i=0
    while i<len(lines):
        line=lines[i];i+=1
        if 'nonisolated(unsafe)' not in line:out.append(line);continue
        need(re.match(r'^\s*nonisolated\(unsafe\) (private static|internal) let ',line) is not None,'unexpected unsafe declaration')
        need(line.rstrip().endswith('='),'unexpected initializer shape')
        need(i<len(lines) and re.match(r'^\s*build\w+\(\)\s*$',lines[i]) is not None,'unexpected initializer')
        declaration=line+lines[i];i+=1
        indent=line[:len(line)-len(line.lstrip())]
        out.extend([indent+'#if compiler(>=5.10)\n',declaration,indent+'#else\n',declaration.replace('nonisolated(unsafe) ',''),indent+'#endif\n']);count+=1
    return ''.join(out).encode(),count

def prepare():
    rows=verified_sources();changes=[];contracts={};syntax=[]
    for name,r in rows.items():
        src=ROOT/r['source']
        for rel in sorted(r['files']):
            if not rel.endswith('.swift'):continue
            old=(src/rel).read_bytes();new=old;details={}
            if rel=='Package.swift':
                new,details=manifest(old,name)
                # SwiftPM selects the untouched original on a modern toolchain.
                if name in ('kwwk','ApelinAgent'):
                    write(BASE/'overlay'/name/'Package@swift-6.1.swift',old)
            elif name in ('kwwk','ApelinAgent'):
                new,count=commas(old);details={'trailing_commas':count}
            elif name=='swift-nio-ssl' and rel in ('Sources/NIOSSL/ByteBufferBIO.swift','Sources/NIOSSL/CustomPrivateKey.swift'):
                new,count=ssl_guard(old);details={'guarded_unsafe_declarations':count}
            if new!=old:
                path=BASE/'overlay'/name/rel;write(path,new)
                patch=''.join(difflib.unified_diff(old.decode().splitlines(keepends=True),new.decode().splitlines(keepends=True),fromfile='a/'+name+'/'+rel,tofile='b/'+name+'/'+rel))
                pp=BASE/'patches'/name/(rel+'.patch');write(pp,patch.encode())
                changes.append({'package':name,'path':rel,'originalSHA256':sha(old),'overlaySHA256':sha(new),'patchSHA256':sha(patch.encode()),**details})
            if rel.startswith('Sources/') and name in ('kwwk','ApelinAgent'):
                # No token except actual trailing comma punctuation may differ.
                a,_=commas(old);need(a==new,'unreviewed production mutation '+rel)
                def contract(d):
                    return {pat:len(re.findall(pat,d.decode())) for pat in (r'\bactor\b',r'@Sendable\b',r'\bSendable\b',r'@MainActor\b',r'\bnonisolated\b')}
                need(contract(old)==contract(new),'concurrency contract changed '+rel)
                contracts[name+'/'+rel]=contract(old)
    result={'schemaVersion':1,'sourceAssemblyComplete':False,'swift59SemanticCompilationVerified':False,'upstream':[{k:v for k,v in r.items() if k not in ('files','manifests')} for r in rows.values()], 'sourceInventories':{n:r['files'] for n,r in rows.items()},'transformerSHA256':sha((ROOT/'tools/local-backport-fdt-transform.py').read_bytes()),'changes':changes,'concurrencyContracts':contracts,'modernManifests':['kwwk/Package@swift-6.1.swift','ApelinAgent/Package@swift-6.1.swift']}
    write(BASE/'port.json',(json.dumps(result,indent=2)+'\n').encode())
    print(json.dumps({'changedFiles':len(changes),'productionFilesChecked':len(contracts),'trailingCommasRemoved':sum(r.get('trailing_commas',0) for r in changes),'semanticCompilation':False}))
    return result
if __name__=='__main__':prepare()
