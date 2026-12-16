#!/usr/bin/env python3
"""Fetch exact codec sources named by the reviewed wrapper (not release binaries).
Does NOT turn the XCFramework wrapper into an iPhone source-build target.
"""
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
import argparse, hashlib, json, subprocess, tarfile, re
ROOT=Path(__file__).resolve().parents[1]
BASE=ROOT/'deps/local-swift59'
def fetch_one(item):
 name, repo, revision=item
 archive=BASE/'archives'/f'{name}-{revision}.tar.gz'
 url=repo.removesuffix('.git').replace('https://github.com/','https://codeload.github.com/')+'/tar.gz/'+revision
 if not archive.exists():
  subprocess.run(['curl','-L','--fail','--connect-timeout','15','--max-time','90',url,'-o',str(archive)],check=True,capture_output=True)
 with tarfile.open(archive) as t:
  if t.pax_headers.get('comment')!=revision:raise ValueError('tar revision mismatch: '+name)
  out=BASE/'native-sources'/name
  if not out.exists():
   for member in t.getmembers():
    parts=Path(member.name).parts[1:]
    if not parts:continue
    if '..' in parts:raise ValueError('unsafe archive')
    member.name=str(Path(name,*parts))
    t.extract(member,BASE/'native-sources',filter='data')
 files=[]
 for f in sorted(out.rglob('*')):
  if f.is_symlink(): files.append({'path':str(f.relative_to(out)),'symlink':str(f.readlink())})
  elif f.is_file():files.append({'path':str(f.relative_to(out)),'sha256':hashlib.sha256(f.read_bytes()).hexdigest()})
 return {'name':name,'repository':repo,'revision':revision,'archive_sha256':hashlib.sha256(archive.read_bytes()).hexdigest(),'files':files,'native_ios_build_verified':False}
def main():
 text=(BASE/'libarchive.xcframework/Upstream.versions').read_text()
 values=dict(re.findall(r'^([A-Z0-9_]+)=(.*)$',text,re.M));items=[]
 for key,name in [('LIBARCHIVE','libarchive'),('XZ','xz'),('ZSTD','zstd'),('LZ4','lz4')]:items.append((name,values[key+'_REPO'],values[key+'_REF']))
 (BASE/'native-sources').mkdir(exist_ok=True)
 with ThreadPoolExecutor(max_workers=4) as pool: result=list(pool.map(fetch_one,items))
 (BASE/'NATIVE-SOURCE-LOCK.json').write_text(json.dumps({'sources':result,'source_build_edge_closed':False},indent=2)+'\n')
 print(json.dumps([{'name':x['name'],'revision':x['revision'],'files':len(x['files'])} for x in result]))
if __name__=='__main__':main()
