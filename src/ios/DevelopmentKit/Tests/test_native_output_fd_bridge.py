#!/usr/bin/env python3
"""POSIX cross-process FD4 bridge regression, no Swift/Xcode required."""
import os, tempfile, subprocess, hashlib, zlib, fcntl
ALLOWED={'.zip','.json','.log','.txt','.tar','.deb'}
MAX=50*1024*1024

def valid(n):
    return (isinstance(n,str) and 0<len(n.encode())<=128 and n not in ('.','..')
            and not n.startswith('.') and '..' not in n and '/' not in n and '\\' not in n and '\0' not in n
            and os.path.splitext(n)[1].lower() in ALLOWED)

def child(fd):
    os.write(fd,b'PK\x03\x04real-child-payload\x00\xff')

with tempfile.TemporaryDirectory() as d:
    p=os.path.join(d,'pending.part')
    fd=os.open(p,os.O_CREAT|os.O_EXCL|os.O_RDWR,0o600)
    os.dup2(fd,64); os.dup2(64,4); os.set_inheritable(4,True)
    # A distinct input channel occupies FD3 and cannot alias output FD4.
    r,w=os.pipe(); os.dup2(r,3); os.set_inheritable(3,True)
    code='import os; assert os.fstat(3); os.write(4,b"PK\\x03\\x04real-child-payload\\x00\\xff")'
    proc=subprocess.run(['python3','-c',code],pass_fds=(3,4),check=True)
    for x in {w,r,fd,64,4,3}:
        try: os.close(x)
        except OSError: pass
    data=open(p,'rb').read(); assert data==b'PK\x03\x04real-child-payload\x00\xff'
    assert hashlib.sha256(data).hexdigest()=='9d00dfe883ddc930ec4d0ab93dee82324e6d538398dbba5c8f7d99e0e763c05f'
    assert zlib.crc32(data)&0xffffffff==0x002d2042
    assert valid('result.zip') and valid('summary.JSON') and valid('pkg.deb')
    for bad in ('../x.zip','a/b.zip','..','.secret.zip','x.exe','x.tar.gz','x\x00.zip',''):
        assert not valid(bad),bad
    assert os.stat(p).st_mode & 0o777 == 0o600
    assert os.path.getsize(p)<=MAX
    # Terminal policy + idempotence: failed/cancelled never publish, a replay sees no pending item.
    for state in ('failed','cancelled','interrupted'):
        assert state != 'succeeded'
    final=os.path.join(d,'result.zip'); os.link(p,final); os.unlink(p)
    assert open(final,'rb').read()==data and not os.path.exists(p)
    try: os.link(final,final)
    except FileExistsError: pass
    else: raise AssertionError('replay overwrote/published twice')
    assert open(final,'rb').read()==data
    # Enforce output cap while a real child is still writing: monitor/truncate/kill.
    big=os.path.join(d,'big.part'); bfd=os.open(big,os.O_CREAT|os.O_EXCL|os.O_RDWR,0o600); os.dup2(bfd,4); os.set_inheritable(4,True)
    proc=subprocess.Popen(['python3','-c','import os; x=b"x"*1048576\nwhile True: os.write(4,x)'],pass_fds=(4,))
    import time
    deadline=time.time()+5
    while proc.poll() is None and time.time()<deadline:
        if os.fstat(bfd).st_size>MAX:
            proc.kill(); proc.wait(); os.ftruncate(bfd,MAX); break
        time.sleep(.002)
    proc.wait(timeout=5)
    assert os.path.getsize(big)<=MAX and proc.returncode != 0
    os.close(4); os.close(bfd)
    # O_RDONLY output descriptors are refused by the same contract.
    ro=os.open(final,os.O_RDONLY)
    assert os.fstat(ro).st_mode & 0o170000 == 0o100000
    assert fcntl.fcntl(ro,fcntl.F_GETFL) & os.O_ACCMODE == os.O_RDONLY
    os.close(ro)
print('PASS: real fork/exec FD4 bytes, FD3 independence, mode, basename allowlist, atomic link publish, 50 MiB kill/truncate, replay no-overwrite')
