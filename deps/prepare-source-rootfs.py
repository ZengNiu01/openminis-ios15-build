#!/usr/bin/env python3
"""Build bundled fakefs resources from the pinned iSH source and reviewed Alpine tar.
No guest program, install script, emulator or downloaded code is executed.
Only the locally compiled standalone conversion tool runs. Linux host validation
is distinct from native-iPhone compilation of the tool or application.
"""
from pathlib import Path,PurePosixPath
import argparse,hashlib,json,os,shutil,sqlite3,stat,struct,subprocess,tarfile,tempfile,zipfile
ROOT=Path(__file__).resolve().parents[1]
SOURCES=('tools/fakefsify.c','tools/fakefs.c','util/fchdir.c','fs/fake-db.c','fs/fake-migrate.c','fs/fake-rebuild.c')
def sha(p):
 h=hashlib.sha256()
 with Path(p).open('rb') as f:
  for b in iter(lambda:f.read(1048576),b''):h.update(b)
 return h.hexdigest()
def need(v,msg):
 if not v:raise ValueError(msg)
def check_archive(path,pin):
 need(len(pin)==64 and sha(path)==pin,'Alpine source archive SHA256 mismatch')
 count=0;busybox=None;regular={};links={}
 with tarfile.open(path,'r:gz') as tf:
  seen=set()
  for member in tf:
   p=PurePosixPath(member.name);name=p.as_posix().removeprefix('./').rstrip('/')
   need(not p.is_absolute() and '..' not in p.parts,'unsafe Alpine archive member')
   if not name or name=='.':continue
   need(name not in seen,'duplicate Alpine archive path: '+name);seen.add(name);count+=1
   need(member.isfile() or member.isdir() or member.issym() or member.islnk(),'unsupported Alpine archive entry '+name)
   if member.isfile():
    b=tf.extractfile(member).read();regular[name]=hashlib.sha256(b).hexdigest()
    if name=='bin/busybox':busybox=b
   elif member.issym():links[name]=member.linkname
 need(busybox and busybox[:6]==b'\x7fELF\x02\x01' and struct.unpack_from('<H',busybox,18)[0]==183,'Alpine busybox must be real ELF64 aarch64')
 need(links.get('bin/sh')=='/bin/busybox','unexpected Alpine guest shell link')
 return {'entries':count,'regularFiles':regular,'symlinks':links,'busyboxSHA256':hashlib.sha256(busybox).hexdigest()}
def copy_patch(src,dest):
 files=[]
 for d,dirs,names in os.walk(src,followlinks=False):
  for name in dirs+names:need(not (Path(d)/name).is_symlink(),'unexpected link in RootfsPatch source')
  for name in names:
   p=Path(d)/name;r=p.relative_to(src);q=dest/r;q.parent.mkdir(parents=True,exist_ok=True);q.write_bytes(p.read_bytes());q.chmod(stat.S_IMODE(p.stat().st_mode));need(sha(q)==sha(p),'patch copy mismatch');files.append({'path':r.as_posix(),'sha256':sha(p)})
 return sorted(files,key=lambda r:r['path'])
def build(args):
 root=args.root.resolve();out=args.output.absolute();archive=args.archive.resolve();pin=args.archive_sha256.lower()
 need(not out.exists(),'output must be fresh; existing resource artifacts are never reused')
 need(not out.resolve().is_relative_to(root) and not root.is_relative_to(out.resolve()),'output overlaps source')
 reviewed=check_archive(archive,pin)
 source=root/'deps/ish';paths=[source/p for p in SOURCES]+[root/'deps/fakefsify-host-log.c']
 need(all(p.is_file() and not p.is_symlink() for p in paths),'missing exact fakefs source/logging adapter')
 source_hashes={p.relative_to(root).as_posix():sha(p) for p in paths}
 cc=shutil.which(args.cc);need(cc,'missing C compiler');out.mkdir(parents=True);tool=out/'fakefsify-host'
 command=[cc,'-O1','-I'+str(source),*map(str,paths),'-lsqlite3','-larchive','-o',str(tool)]
 with (out/'build.log').open('wb') as log:
  subprocess.run(command,stdout=log,stderr=subprocess.STDOUT,check=True)
 tree=out/'alpine-rootfs'
 with (out/'convert.log').open('wb') as log:subprocess.run([str(tool),str(archive),str(tree)],stdout=log,stderr=subprocess.STDOUT,check=True)
 need((tree/'meta.db').is_file() and (tree/'data/bin/busybox').is_file(),'converter produced no fakefs database/data')
 db=sqlite3.connect(tree/'meta.db')
 try:
  checkpoint=db.execute('pragma wal_checkpoint(truncate)').fetchone()
  need(checkpoint[0]==0,'fakefs WAL checkpoint busy')
  need(db.execute('pragma integrity_check').fetchall()==[('ok',)],'fakefs SQLite integrity check failed')
  db_count=db.execute('select count(*) from paths').fetchone()[0]
  need(db_count>=reviewed['entries']-5,'fakefs lost archive metadata paths')
 finally:db.close()
 # fakefs stores guest symlink targets as ordinary data and mode in SQLite.
 # Never create host links or mutate data after metadata conversion.
 need((tree/'data/bin/sh').read_text()=='/bin/busybox','fakefs shell link data mismatch')
 for rel,digest in reviewed['regularFiles'].items():
  p=tree/'data'/rel;need(p.is_file() and sha(p)==digest,'fakefs regular-file conversion mismatch '+rel)
 patch_files=copy_patch(source/'app/RootfsPatch.bundle',out/'RootfsPatch.bundle')
 zpath=out/'alpine-rootfs.zip'
 with zipfile.ZipFile(zpath,'w',zipfile.ZIP_DEFLATED,compresslevel=6) as z:
  for directory,dirs,names in os.walk(tree,followlinks=False):
   for name in dirs+names:need(not (Path(directory)/name).is_symlink(),'converter emitted unexpected host symlink')
   for name in sorted(names):
    p=Path(directory)/name
    need(not name.endswith(('-wal','-shm')),'SQLite was not checkpointed')
    z.write(p,p.relative_to(out).as_posix())
 with zipfile.ZipFile(zpath) as z:
  need(z.testzip() is None,'resource ZIP CRC failure')
  for info in z.infolist():need(hashlib.sha256(z.read(info)).hexdigest()==sha(out/info.filename),'ZIP byte mismatch '+info.filename)
 need(source_hashes=={p.relative_to(root).as_posix():sha(p) for p in paths},'source changed during production')
 report={'schemaVersion':1,'sourceArchiveSHA256':pin,'sourceArchiveBytes':archive.stat().st_size,'archiveEntries':reviewed['entries'],'verifiedRegularFiles':len(reviewed['regularFiles']),'fakefsMetadataPaths':db_count,'busyboxArchitecture':'aarch64','busyboxSHA256':reviewed['busyboxSHA256'],'converterSources':source_hashes,'converterCommand':command,'converterSHA256':sha(tool),'rootfsZIP':{'path':zpath.name,'sha256':sha(zpath),'bytes':zpath.stat().st_size},'rootfsPatchFiles':patch_files,'resourcesProduced':True,'guestProgramsExecuted':False,'applicationBuilt':False,'deviceExecutionVerified':False,'configuration':'Unmodified official Alpine filesystem; application runtime supplies session setup.'}
 (out/'resource-production.json').write_text(json.dumps(report,indent=2)+'\n');return report
def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--root',type=Path,default=ROOT);p.add_argument('--archive',type=Path,required=True);p.add_argument('--archive-sha256',required=True);p.add_argument('--cc',default='clang');p.add_argument('--output',type=Path,required=True);a=p.parse_args()
 try:print(json.dumps(build(a),indent=2));return 0
 except (ValueError,OSError,subprocess.CalledProcessError,sqlite3.Error,tarfile.TarError) as e:print(json.dumps({'resourcesProduced':False,'applicationBuilt':False,'error':str(e)}));return 2
if __name__=='__main__':raise SystemExit(main())
