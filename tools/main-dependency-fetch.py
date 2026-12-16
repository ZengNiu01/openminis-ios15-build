#!/usr/bin/env python3
"""Review-only official GitHub source acquisition; NEVER runs fetched code.
Raw archive originals stay outside delivery. Export policy is separate.
"""
import argparse, concurrent.futures, hashlib, json, pathlib, re, subprocess, tarfile, time, urllib.parse
WORK=pathlib.Path('/var/minis/workspace/main-dependency-work')
SELECT=[('swiftanthropic','jamesrochabrun/SwiftAnthropic','v2.2.0','2.2.0'),('swift-cmark','swiftlang/swift-cmark','0.9.0','0.9.0'),('swiftmath','mgriebling/SwiftMath','1.7.3','1.7.3'),('realtimecutvadlibrary','helloooideeeeea/RealTimeCutVADLibrary','1.0.14','1.0.14'),('async-http-client','swift-server/async-http-client','1.25.2','1.25.2'),
('swift-nio','apple/swift-nio','2.78.0','2.78.0'),('swift-nio-ssl','apple/swift-nio-ssl','2.27.1','2.27.1'),('swift-nio-http2','apple/swift-nio-http2','1.19.0','1.19.0'),('swift-nio-extras','apple/swift-nio-extras','1.13.0','1.13.0'),('swift-nio-transport-services','apple/swift-nio-transport-services','1.19.0','1.19.0'),('swift-log','apple/swift-log','1.4.4','1.4.4'),('swift-atomics','apple/swift-atomics','1.2.0','1.2.0'),('swift-algorithms','apple/swift-algorithms','1.0.0','1.0.0'),('swift-collections','apple/swift-collections','1.1.4','1.1.4'),('swift-system','apple/swift-system','1.4.0','1.4.0'),('swift-numerics','apple/swift-numerics','1.0.0','1.0.0'),('swift-docc-plugin','swiftlang/swift-docc-plugin','1.3.0','1.3.0'),('realtimecutvadcxxlibrary','helloooideeeeea/RealTimeCutVADCXXLibrary','v1.0.2','1.0.2'),('realtimecutvadlibraryforxcframework','helloooideeeeea/RealTimeCutVADLibraryForXCFramework','v1.0.3','1.0.3')]
def fetch(url, path, limit=300_000_000):
    path=pathlib.Path(path); path.parent.mkdir(parents=True,exist_ok=True)
    if path.exists() and path.stat().st_size: return path.read_bytes()
    tmp=path.with_suffix(path.suffix+'.partial')
    cmd=['curl','-fLsS','--connect-timeout','8','--max-time','180','--retry','3','--retry-all-errors',url,'-o',str(tmp)]
    r=subprocess.run(cmd,capture_output=True,text=True)
    if r.returncode: raise RuntimeError(f'curl failed {url}: {r.stderr[-500:]}')
    if tmp.stat().st_size>limit: raise RuntimeError('response too large')
    tmp.replace(path); return path.read_bytes()
def api(repo, route, dest):
    return json.loads(fetch(f'https://api.github.com/repos/{repo}/{route}',dest,30_000_000))
def acquire(row):
    ident,repo,tag,version=row; ev=WORK/'evidence'/ident; ev.mkdir(parents=True,exist_ok=True)
    existing=WORK/'refs'/(repo.split('/')[1]+'tags.json')
    if existing.is_file():
        selected=next(r for r in json.loads(existing.read_text()) if r['name']==tag)
        ref={'ref':'refs/tags/'+tag,'object':{'type':'commit','sha':selected['commit']['sha']},'evidence':'official tags API peeled commit; not raw tag object'}
        (ev/'tag-ref.json').write_text(json.dumps(ref,indent=2)+'\n')
    else:
        ref=api(repo,'git/ref/tags/'+urllib.parse.quote(tag,safe=''),ev/'tag-ref.json')
    obj=ref['object']; chain=[obj]
    while obj['type']=='tag':
        obj=api(repo,'git/tags/'+obj['sha'],ev/('tag-'+obj['sha']+'.json'))['object']; chain.append(obj)
    if obj['type']!='commit' or not re.fullmatch('[0-9a-f]{40}',obj['sha']): raise RuntimeError('not commit')
    rev=obj['sha']
    if (ev/'commit.json').exists():
        commit=json.loads((ev/'commit.json').read_text())
        tree=api(repo,'git/trees/'+commit['tree']['sha']+'?recursive=1',ev/'tree.json')
    else:
        tree=api(repo,'git/trees/'+rev+'?recursive=1',ev/'tree.json')
        # GitHub accepts a commit as tree query identifier. Compute root tree
        # from its immediate entries rather than mislabeling returned sha=rev.
        roots=[f for f in tree['tree'] if '/' not in f['path']]
        roots.sort(key=lambda f:(f['path']+('/' if f['type']=='tree' else '')).encode())
        raw=b''.join((f['mode'].lstrip('0')+' '+f['path']).encode()+b'\0'+bytes.fromhex(f['sha']) for f in roots)
        root=hashlib.sha1(b'tree '+str(len(raw)).encode()+b'\0'+raw).hexdigest()
        commit={'tree':{'sha':root},'note':'root tree computed from official recursive tree at pinned commit, not commit API evidence'}
    if tree.get('truncated'): raise RuntimeError('truncated tree')
    archive=WORK/'archives'/f'{ident}-{rev}.tar.gz'
    url=f'https://codeload.github.com/{repo}/tar.gz/{rev}'
    data=fetch(url,archive)
    dest=WORK/('o/nio' if ident=='swift-nio' else 'originals/'+ident)
    if not dest.exists():
        dest.mkdir(parents=True)
        with tarfile.open(archive,'r:gz') as tf:
            for m in tf.getmembers():
                parts=pathlib.PurePosixPath(m.name).parts[1:]
                if not parts: continue
                if '..' in parts or m.islnk(): raise RuntimeError('unsafe archive member')
                p=dest.joinpath(*parts)
                if m.isdir(): p.mkdir(parents=True,exist_ok=True)
                elif m.issym():
                    p.parent.mkdir(parents=True,exist_ok=True); p.symlink_to(m.linkname)
                elif m.isfile():
                    p.parent.mkdir(parents=True,exist_ok=True); p.write_bytes(tf.extractfile(m).read()); p.chmod(m.mode & 0o777)
                else: raise RuntimeError('unexpected archive member')
    mismatches=[]; blobs=0; modules=[]
    for f in tree['tree']:
        if f['type']=='commit': modules.append(f); continue
        if f['type']!='blob': continue
        p=dest/f['path']; blobs+=1
        if not p.exists() and not p.is_symlink(): mismatches.append({'path':f['path'],'problem':'missing'}); continue
        b=str(p.readlink()).encode() if p.is_symlink() else p.read_bytes()
        observed=hashlib.sha1(b'blob '+str(len(b)).encode()+b'\0'+b).hexdigest()
        if observed!=f['sha']: mismatches.append({'path':f['path'],'expected':f['sha'],'observed':observed})
    record={'identity':ident,'repository':'https://github.com/'+repo,'tag':tag,'version':version,'revision':rev,'tagObjectChain':chain,'tree':commit['tree']['sha'],'archiveURL':url,'archiveSHA256':hashlib.sha256(data).hexdigest(),'archiveBytes':len(data),'gitBlobsChecked':blobs,'mismatches':mismatches,'gitlinks':modules,'acquiredAtUTC':time.strftime('%Y-%m-%dT%H:%M:%SZ',time.gmtime()),'method':'official HTTPS Git ref -> peeled commit -> tree; every archive blob checked against official Git tree; no fetched code executed','cryptographicSignatureVerified':False}
    (ev/'acquisition.json').write_text(json.dumps(record,indent=2)+'\n')
    if mismatches: raise RuntimeError(f'{ident} blob mismatches {mismatches[:3]}')
    return record
if __name__=='__main__':
    p=argparse.ArgumentParser(); p.add_argument('identities',nargs='*'); a=p.parse_args()
    rows=[r for r in SELECT if not a.identities or r[0] in a.identities]
    failed = not rows
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as ex:
        futures={ex.submit(acquire,r):r[0] for r in rows}
        for f in concurrent.futures.as_completed(futures):
            try:
                r=f.result(); print(json.dumps({k:r[k] for k in ('identity','tag','revision','archiveBytes','gitBlobsChecked','mismatches','gitlinks')}),flush=True)
            except Exception as e:
                failed=True; print(futures[f]+': ERROR '+str(e),flush=True)
    raise SystemExit(1 if failed else 0)
