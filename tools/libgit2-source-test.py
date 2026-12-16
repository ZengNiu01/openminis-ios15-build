#!/usr/bin/env python3
"""Compile static-only C integration test; independently verify Git objects and HTTPS."""
import argparse,hashlib,http.server,json,os,pathlib,shutil,socket,ssl,subprocess,tempfile,threading
ROOT=pathlib.Path(__file__).resolve().parents[1]
BASE=ROOT/'deps/libgit2-source'
EVIDENCE=BASE/'evidence'
def run(cmd,**kwargs):
    result=subprocess.run(list(map(str,cmd)),check=True,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,**kwargs)
    print(result.stdout,end='',flush=True)
    return result.stdout
class GitHTTP(http.server.BaseHTTPRequestHandler):
    # Minimal read-only smart HTTP endpoint using system Git solely as the peer.
    # The client under test is the just-compiled static libgit2 closure.
    repo=None
    def do_GET(self):
        if self.path!='/repo.git/info/refs?service=git-upload-pack': self.send_error(404); return
        data=subprocess.check_output(['git','upload-pack','--stateless-rpc','--advertise-refs',str(self.repo)])
        body=b'001e# service=git-upload-pack\n0000'+data
        self.send_response(200); self.send_header('Content-Type','application/x-git-upload-pack-advertisement'); self.send_header('Content-Length',str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_POST(self):
        if self.path!='/repo.git/git-upload-pack': self.send_error(404); return
        body=self.rfile.read(int(self.headers['Content-Length']))
        data=subprocess.run(['git','upload-pack','--stateless-rpc',str(self.repo)],input=body,stdout=subprocess.PIPE,check=True).stdout
        self.send_response(200); self.send_header('Content-Type','application/x-git-upload-pack-result'); self.send_header('Content-Length',str(len(data))); self.end_headers(); self.wfile.write(data)
    def log_message(self,fmt,*args): print('HTTPS_PEER '+fmt%args,flush=True)
def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output',type=pathlib.Path,default=ROOT.parent/'completion-1556/libgit2-build')
    args=parser.parse_args()
    output=args.output.resolve()
    if output==ROOT or ROOT in output.parents: parser.error('--output must be outside the project source tree')
    prefix=output/'linux/prefix'
    EVIDENCE.mkdir(exist_ok=True)
    exe=output/'linux/source-smoke'
    libs=['libgit2.a','libssh2.a','libmbedtls.a','libmbedx509.a','libmbedcrypto.a','libz.a']
    run(['clang','-std=c99','-D_POSIX_C_SOURCE=200809L','-I'+str(prefix/'include'),ROOT/'tools/libgit2-source-smoke.c','-o',exe,'-Wl,--start-group',*[prefix/'lib'/x for x in libs],'-Wl,--end-group','-lpthread','-ldl'])
    deps=run(['ldd',exe]); assert not any(s in deps for s in ['libgit2','libssh2','mbed','libz.so']),deps
    result={'static_backend_link':True,'cases':[]}
    with tempfile.TemporaryDirectory(prefix='libgit2-source-') as tmp:
        work=pathlib.Path(tmp)
        output=run([exe,work]); (EVIDENCE/'data-test.log').write_text(output)
        ids=dict(line.split('=',1) for line in output.splitlines() if line.split('=',1)[0] in ['blob1','blob2','tree1','tree2','commit1','commit2','tag'])
        repo=work/'repo'
        for name,data in [('blob1',b'libgit2 source closure\nfirst line\n'),('blob2',b'libgit2 source closure\nsecond line\nthird line\n')]:
            expect=hashlib.sha1(b'blob '+str(len(data)).encode()+b'\0'+data).hexdigest()
            assert ids[name]==expect,(name,ids[name],expect)
        assert run(['git','-C',repo,'rev-parse','HEAD']).strip()==ids['commit2']
        assert run(['git','-C',repo,'rev-parse','HEAD:data.txt']).strip()==ids['blob2']
        run(['git','-C',repo,'fsck','--full','--strict'])
        result['cases']+=['repo-init','blob-write-read-exact','independent-blob-sha1','index-tree-commit-parent','diff-exact-content','annotated-tag','local-clone','missing-ref','missing-object','invalid-oid','missing-repository','git-fsck-strict']
        key=work/'key.pem'; cert=work/'cert.pem'
        run(['openssl','req','-x509','-newkey','rsa:2048','-nodes','-keyout',key,'-out',cert,'-days','1','-subj','/CN=localhost','-addext','subjectAltName=DNS:localhost'])
        GitHTTP.repo=repo
        server=http.server.ThreadingHTTPServer(('127.0.0.1',0),GitHTTP)
        context=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); context.load_cert_chain(cert,key); server.socket=context.wrap_socket(server.socket,server_side=True)
        thread=threading.Thread(target=server.serve_forever,daemon=True); thread.start()
        url=f'https://localhost:{server.server_port}/repo.git'
        try:
            env=os.environ.copy(); env.pop('SSL_CERT_FILE',None); env.pop('SSL_CERT_DIR',None); env.pop('LIBGIT2_SOURCE_TEST_CA',None)
            run([exe,'clone',url,work/'untrusted','cert'],env=env)
            env['LIBGIT2_SOURCE_TEST_CA']=str(cert)
            run([exe,'clone',url,work/'https-clone','ok'],env=env)
            assert run(['git','-C',work/'https-clone','rev-parse','HEAD']).strip()==ids['commit2']
            assert (work/'https-clone/data.txt').read_bytes()==b'libgit2 source closure\nsecond line\nthird line\n'
            result['cases']+=['https-untrusted-cert-rejected','https-trusted-cert-smart-clone','https-clone-data-exact']
        finally: server.shutdown(); server.server_close()
        # Closed localhost port exercises libssh2 transport without remote services.
        sock=socket.socket(); sock.bind(('127.0.0.1',0)); port=sock.getsockname()[1]; sock.close()
        run([exe,'clone',f'ssh://git@127.0.0.1:{port}/missing.git',work/'ssh-negative','fail'])
        result['cases']+=['ssh-libssh2-connection-negative']
    result.update(status='PASS',count=len(result['cases']),https_network='local TLS smart HTTP',ssh_positive='not run: no SSH daemon/credentials; compiled backend plus refused-localhost negative only')
    (EVIDENCE/'test-result.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps(result,indent=2))
if __name__=='__main__': main()
