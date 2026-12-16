#!/usr/bin/env python3
"""Isolated portable checks of the production session opener (no legacy tests)."""
import ctypes, errno, fcntl, json, os, pathlib, subprocess, tempfile
ROOT = pathlib.Path('/var/minis/workspace/mdv')
SRC = ROOT / 'src/ios/DevelopmentKit'
checks = []
def check(label, condition):
    assert condition, label
    checks.append(label)
with tempfile.TemporaryDirectory(prefix='round12-input-') as t:
    base = pathlib.Path(t)
    so = base/'scope.so'
    subprocess.run(['cc','-shared','-fPIC','-Wall','-Wextra','-Werror','-std=c11','-D_GNU_SOURCE',str(SRC/'DevelopmentInputScope.c'),'-o',str(so)], check=True)
    lib = ctypes.CDLL(str(so),use_errno=True)
    fn = lib.minis_dev_open_session_input
    fn.argtypes = [ctypes.c_char_p]*6+[ctypes.c_uint64]
    fn.restype = ctypes.c_int
    library = base/'Library'; session = library/'MinisChat/minis/current'
    names = ['workspace','attachments','offloads','browser']
    anchors = [session/n for n in names]
    for p in anchors: p.mkdir(parents=True)
    other = library/'MinisChat/minis/other/workspace'
    other.mkdir(parents=True); (other/'foreign').write_bytes(b'secret')
    payload = bytes(range(256))*2048
    for p in anchors: (p/'input.bin').write_bytes(payload)
    def call(path, maximum=2**31):
        args=[str(path),str(library),*map(str, anchors)]
        ctypes.set_errno(0)
        fd=fn(*[x.encode() for x in args],maximum)
        return fd,ctypes.get_errno()
    def refused(label,path,maximum=2**31,expected=None):
        fd,err=call(path,maximum)
        if fd>=0: os.close(fd)
        check(label,fd<0 and (expected is None or err==expected))
    before=set(str(p.relative_to(library)) for p in library.rglob('*'))
    for i,name in enumerate(names):
        for spelling in [f'/var/minis/{name}/input.bin',str(anchors[i]/'input.bin')]:
            fd,err=call(spelling)
            check(name+' opened '+('guest' if spelling.startswith('/var/minis/') else 'host'),fd>=0)
            st=os.fstat(fd); original=(anchors[i]/'input.bin').stat()
            check(name+' same dev/inode',(st.st_dev,st.st_ino)==(original.st_dev,original.st_ino))
            check(name+' readonly',fcntl.fcntl(fd,fcntl.F_GETFL)&os.O_ACCMODE==os.O_RDONLY)
            check(name+' cloexec',fcntl.fcntl(fd,fcntl.F_GETFD)&fcntl.FD_CLOEXEC !=0)
            os.lseek(fd,17,os.SEEK_SET)
            check(name+' offset exact',os.pread(fd,262144,11)==payload[11:11+262144])
            check(name+' maximum page exact',len(os.pread(fd,262144,0))==262144)
            check(name+' shared offset preserved',os.lseek(fd,0,os.SEEK_CUR)==17)
            check(name+' EOF bounded',os.pread(fd,16,len(payload)-3)==payload[-3:])
            check(name+' beyond EOF empty',os.pread(fd,16,len(payload)+100)==b'')
            os.close(fd)
    after=set(str(p.relative_to(library)) for p in library.rglob('*'))
    check('no copied or temporary input files',before==after)
    refused('cross session host path',other/'foreign')
    for p in ['/var/minis/workspace/../attachments/input.bin','/var/minis/workspace//input.bin','/var/minis/workspace/./input.bin','/var/minis/workspace/input.bin/','/var/minis/workspace','/var/minis/workspace2/input.bin','/var/minis/shared/secret','/var/minis/memory/secret','/var/minis/skills/secret','/var/minis/mounts/external/secret','/etc/passwd']:
        refused('denied '+p,p)
    refused('oversized input','/var/minis/workspace/input.bin',len(payload)-1,errno.EFBIG)
    (anchors[0]/'escape').symlink_to(other,target_is_directory=True)
    (anchors[0]/'leaf').symlink_to(other/'foreign')
    (anchors[0]/'internal').symlink_to(anchors[0]/'input.bin')
    for n in ['escape/foreign','leaf','internal']: refused('symlink '+n,'/var/minis/workspace/'+n)
    os.link(other/'foreign',anchors[0]/'hard')
    refused('hardlink','/var/minis/workspace/hard')
    try:
        os.mkfifo(anchors[0]/'fifo')
        refused('fifo nonblocking','/var/minis/workspace/fifo')
    except PermissionError:
        pass  # iSH shared filesystem cannot create FIFOs; report device gap.
    refused('directory','/var/minis/workspace/escape')
    (anchors[0]/'nested').mkdir(); (anchors[0]/'nested/deep').write_bytes(b'x')
    fd,_=call('/var/minis/workspace/nested/deep');check('nested regular allowed',fd>=0);os.close(fd)
    # A previously opened descriptor stays bound to the inode on rename/replacement.
    fd,_=call('/var/minis/workspace/input.bin')
    os.rename(anchors[0]/'input.bin',anchors[0]/'original.bin')
    (anchors[0]/'input.bin').write_bytes(b'replacement')
    check('rename/replacement keeps original FD',os.pread(fd,32,0)==payload[:32])
    os.close(fd)
    # Sparse input proves large-file pagination without allocating/copying 3 GiB.
    large=anchors[0]/'large.bin'; largefd=os.open(large,os.O_RDWR|os.O_CREAT|os.O_EXCL,0o600)
    os.ftruncate(largefd,3*2**30);os.pwrite(largefd,b'end',3*2**30-3);os.close(largefd)
    refused('imports keep 2GiB cap','/var/minis/workspace/large.bin',2**31,errno.EFBIG)
    fd,_=call('/var/minis/workspace/large.bin',2**63-1)
    check('paged file larger than 2GiB opens',fd>=0)
    check('large-file exact tail',os.pread(fd,16,3*2**30-3)==b'end');os.close(fd)
    # A symlinked bucket must fail, including bucket ancestors below Library.
    os.rename(anchors[3],session/'saved-browser')
    anchors[3].symlink_to(session/'saved-browser',target_is_directory=True)
    refused('symlinked bucket','/var/minis/browser/input.bin')
    legacy=lib.minis_dev_open_routed_input
    legacy.argtypes=[ctypes.c_char_p]*4+[ctypes.c_uint64];legacy.restype=ctypes.c_int
    fd=legacy(b'/var/minis/workspace/input.bin',str(library).encode(),str(anchors[0]).encode(),str(anchors[1]).encode(),2**31)
    check('legacy two-bucket ABI retained',fd>=0);os.close(fd)
print(json.dumps({'suite':'round12 production C opener','passed':len(checks),'checks':checks,'limits':'Linux C opener/pread only; Darwin host Swift, XPC, APFS clone and iOS device require separate verification'},ensure_ascii=False,indent=2))
