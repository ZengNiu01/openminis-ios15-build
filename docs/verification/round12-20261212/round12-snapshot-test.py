#!/usr/bin/env python3
"""Portable behavioral check of descriptor snapshot strategy, not Swift typecheck.
On Darwin also calls the real fclonefileat API; elsewhere tests exact-copy fallback.
"""
import ctypes, errno, json, os, pathlib, sys, tempfile
checks=[]; paths=[]
def check(label,value):
    assert value,label
    checks.append(label)
def version(fd):
    s=os.fstat(fd)
    return s.st_dev,s.st_ino,s.st_mode,s.st_nlink,s.st_size,s.st_mtime_ns,s.st_ctime_ns
def snapshot(fd,path,force_copy=False):
    before=version(fd); cloned=False
    if sys.platform=='darwin' and not force_copy:
        libc=ctypes.CDLL(None,use_errno=True)
        clone=libc.fclonefileat
        clone.argtypes=[ctypes.c_int,ctypes.c_int,ctypes.c_char_p,ctypes.c_uint]
        clone.restype=ctypes.c_int
        cloned=clone(fd,-2,os.fsencode(path),0)==0  # Darwin AT_FDCWD
        if not cloned and ctypes.get_errno() not in (errno.ENOTSUP,errno.EXDEV,errno.ENOSYS,errno.EINVAL):
            raise OSError(ctypes.get_errno(),'fclonefileat')
    out=os.open(path,os.O_RDONLY if cloned else os.O_RDWR|os.O_CREAT|os.O_EXCL,0o600)
    try:
        os.fchmod(out,0o600)
        if not cloned:
            total=0
            while total<before[4]:
                b=os.pread(fd,min(1048576,before[4]-total),total)
                if not b: raise RuntimeError('source truncated')
                written=0
                while written<len(b): written+=os.write(out,b[written:])
                total+=len(b)
        if before!=version(fd): raise RuntimeError('source changed')
        check('snapshot size matches',os.fstat(out).st_size==before[4])
        check('snapshot inode independent',version(out)[:2]!=before[:2])
        paths.append('APFS clone' if cloned else 'portable copy')
        return out
    except:
        os.close(out);raise
with tempfile.TemporaryDirectory(prefix='round12-snapshot-') as t:
    root=pathlib.Path(t); source=root/'source'
    payload=bytes(range(256))*8193;source.write_bytes(payload)
    fd=os.open(source,os.O_RDONLY)
    os.lseek(fd,13,os.SEEK_SET)
    for force,label in [(False,'preferred'),(True,'forced fallback')]:
        out=snapshot(fd,root/label,force)
        check(label+' exact bytes',os.pread(out,len(payload),0)==payload)
        check(label+' source offset preserved',os.lseek(fd,0,os.SEEK_CUR)==13)
        check(label+' private mode',os.fstat(out).st_mode&0o777==0o600)
        with source.open('r+b') as f: f.write(b'changed')
        check(label+' independent after source mutation',os.pread(out,len(payload),0)==payload)
        os.close(out)
        source.write_bytes(payload)
    occupied=root/'occupied';occupied.write_bytes(b'keep')
    try:
        snapshot(fd,occupied,True)
        raise AssertionError('overwrote existing snapshot')
    except FileExistsError: pass
    check('exclusive fallback keeps existing destination',occupied.read_bytes()==b'keep')
    os.close(fd)
print(json.dumps({'suite':'descriptor snapshot behavioral reference','passed':len(checks),'paths':paths,'checks':checks,'APFS_device_test':sys.platform=='darwin','limit':'Tests a portable reference of the strategy; production Swift snapshot requires Apple SDK build/device execution.'},indent=2))
