#!/usr/bin/env python3
"""Acquire supplementary Linux backend sources; tag PAX comments resolve immutable commits."""
import concurrent.futures, hashlib, json, pathlib, subprocess, tarfile
ROOT = pathlib.Path(__file__).resolve().parents[1]
BASE = ROOT / 'deps/libgit2-source'
SPECS = [('libgit2','libgit2/libgit2','49e408b3208bc3093757a1c2db938d3590f3f412','1.9.7','wrapper-exact'),('mbedtls','Mbed-TLS/mbedtls','v2.28.10','2.28.10','linux-supplement'),('libssh2','libssh2/libssh2','libssh2-1.11.1','1.11.1','linux-supplement'),('zlib','madler/zlib','v1.3.1','1.3.1','linux-supplement')]
def fetch(spec):
    name,repo,ref,version,role=spec
    archive=BASE/'archives'/f'{name}-{ref}.tar.gz'
    previous=BASE/'sources.lock.json'
    pinned=next((x for x in json.loads(previous.read_text())['packages'] if x['name']==name),None) if previous.exists() else None
    # Preserve original archive naming as it affects gzip bytes; reject a moved
    # tag by the recorded SHA256 and PAX commit rather than silently re-pin.
    url=pinned['source_url'] if pinned else f'https://codeload.github.com/{repo}/tar.gz/{ref}'
    if not archive.exists():
        subprocess.run(['curl','-fL','--retry','2','--max-time','110',url,'-o',str(archive)],check=True)
    digest=hashlib.sha256(archive.read_bytes()).hexdigest()
    if pinned and digest!=pinned['archive_sha256']: raise RuntimeError(f'{name}: archive SHA256 mismatch')
    with tarfile.open(archive) as tf:
        commit=tf.pax_headers.get('comment','')
        if len(commit)!=40: raise RuntimeError(f'{name}: missing immutable GitHub PAX commit')
        if role=='wrapper-exact' and commit!=ref: raise RuntimeError('wrapper pin mismatch')
    target=BASE/'src'/name
    if not target.exists():
        target.mkdir(parents=True)
        subprocess.run(['tar','-xzf',str(archive),'--strip-components=1','-C',str(target)],check=True)
    return dict(name=name,repository=f'https://github.com/{repo}.git',requested_ref=ref,revision=commit,version=version,role=role,source=str(target.relative_to(ROOT)),archive=str(archive.relative_to(ROOT)),archive_sha256=hashlib.sha256(archive.read_bytes()).hexdigest(),source_url=url,immutable_url=f'https://codeload.github.com/{repo}/tar.gz/{commit}')
if __name__=='__main__':
    BASE.joinpath('archives').mkdir(parents=True,exist_ok=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as ex: packages=list(ex.map(fetch,SPECS))
    lock={'schema':1,'scope':'Exact wrapper libgit2 pin plus explicitly selected Linux TLS/SSH/zlib supplements; no binary XCFramework','packages':packages}
    BASE.joinpath('sources.lock.json').write_text(json.dumps(lock,indent=2)+'\n')
    print(json.dumps(lock,indent=2))
