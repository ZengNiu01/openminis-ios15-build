#!/usr/bin/env python3
"""Additional official codeload acquisition. No install/build scripts executed."""
import hashlib,json,pathlib,tarfile,importlib.util
s=importlib.util.spec_from_file_location('fetch',str(pathlib.Path(__file__).with_name('main-dependency-fetch.py')));m=importlib.util.module_from_spec(s);s.loader.exec_module(m)
ROWS=[('swift-docc-symbolkit','swiftlang/swift-docc-symbolkit','1.0.0','symbolkit-tag.tar.gz','tag'),('webrtc-audio-processing','helloooideeeeea/webrtc-audio-processing','master','webrtc-master.tar.gz','branch'),('abseil-cpp','abseil/abseil-cpp','20230125.1','abseil-tag.tar.gz','tag'),('swift-argument-parser','apple/swift-argument-parser','1.0.1','argument-parser-tag.tar.gz','tag')]
def go(row):
 ident,repo,ref,archive,kind=row;a=m.WORK/'archives'/archive
 with tarfile.open(a) as tf:
  rev=tf.pax_headers.get('comment','')
  if not __import__('re').fullmatch('[0-9a-f]{40}',rev):raise ValueError('missing Git archive commit comment')
  d=m.WORK/'originals'/ident;d.mkdir(parents=True,exist_ok=True)
  for f in tf.getmembers():
   pp=pathlib.PurePosixPath(f.name).parts[1:]
   if not pp:continue
   if '..' in pp or f.islnk():raise ValueError('unsafe path')
   p=d.joinpath(*pp)
   if f.isdir():p.mkdir(parents=True,exist_ok=True)
   elif f.isfile():p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes(tf.extractfile(f).read());p.chmod(f.mode&0o777)
   elif f.issym():p.parent.mkdir(parents=True,exist_ok=True);p.symlink_to(f.linkname) if not p.is_symlink() else None
   else:raise ValueError('unsupported member')
 # Fetch the exact observed commit independently of mutable tag/branch URL.
 commit_url=f'https://codeload.github.com/{repo}/tar.gz/{rev}'
 fixed=m.WORK/'archives'/f'{ident}-{rev}.tar.gz';m.fetch(commit_url,fixed)
 def files(path):
  with tarfile.open(path) as t:return {'/'.join(f.name.split('/')[1:]):hashlib.sha256(t.extractfile(f).read()).hexdigest() for f in t if f.isfile()}
 if files(a)!=files(fixed):raise ValueError('tag and commit archive bytes differ')
 ev=m.WORK/'evidence'/ident;ev.mkdir(parents=True,exist_ok=True)
 rec={'identity':ident,'repository':'https://github.com/'+repo,'tag':ref if kind=='tag' else None,'branchObserved':ref if kind=='branch' else None,'version':ref if kind=='tag' else None,'revision':rev,'archiveURL':commit_url,'archiveSHA256':hashlib.sha256(fixed.read_bytes()).hexdigest(),'archiveBytes':fixed.stat().st_size,'gitBlobsChecked':None,'mismatches':[],'gitlinks':[],'method':'official tag/branch codeload tar PAX Git commit comment, then pinned-commit codeload archive; all regular-file SHA256 equal; no independent Git tree API due rate limit','cryptographicSignatureVerified':False}
 (ev/'acquisition.json').write_text(json.dumps(rec,indent=2)+'\n');print(json.dumps(rec))
if __name__=='__main__':
 for row in ROWS:go(row)
