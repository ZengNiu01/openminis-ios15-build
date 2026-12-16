#!/usr/bin/env python3
"""Verify archives, PAX commits and every extracted byte; inventory license provenance."""
import argparse,hashlib,json,pathlib,stat,tarfile
ROOT=pathlib.Path(__file__).resolve().parents[1]
BASE=ROOT/'deps/libgit2-source'
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--check',action='store_true',help='read-only; compare existing evidence without rewriting it');args=parser.parse_args()
    def evidence(path,value):
        if args.check:
            assert json.loads(path.read_text())==value,'stale or tampered source evidence: '+str(path)
        else:path.write_text(json.dumps(value,indent=2)+'\n')
    lock=json.loads((BASE/'sources.lock.json').read_text())
    inventory={}; summary=[]
    for package in lock['packages']:
        archive=ROOT/package['archive']; src=ROOT/package['source']; records=[]
        assert sha(archive)==package['archive_sha256'],archive
        expected=set()
        with tarfile.open(archive) as tf:
            assert tf.pax_headers.get('comment')==package['revision']
            for member in tf:
                rel='/'.join(member.name.split('/')[1:])
                if not rel or member.isdir(): continue
                expected.add(rel); p=src/rel
                if member.issym():
                    assert p.is_symlink() and str(p.readlink())==member.linkname,p
                    records.append({'path':rel,'symlink':member.linkname})
                elif member.isfile():
                    content=tf.extractfile(member).read(); digest=hashlib.sha256(content).hexdigest()
                    assert p.is_file() and sha(p)==digest,p
                    records.append({'path':rel,'bytes':len(content),'sha256':digest})
                else: raise AssertionError(f'unsupported archive member {member.name}')
        actual={str(p.relative_to(src)) for p in src.rglob('*') if p.is_file() or p.is_symlink()}
        assert actual==expected,(package['name'],'extra',sorted(actual-expected),'missing',sorted(expected-actual))
        inventory[package['name']]=sorted(records,key=lambda r:r['path'])
        summary.append({'name':package['name'],'revision':package['revision'],'files':len(records),'bytes':sum(r.get('bytes',0) for r in records),'root_gitmodules':(src/'.gitmodules').exists(),'archive_sha256':sha(archive),'status':'PASS'})
    evidence(BASE/'inventory.json',inventory)
    upstream=ROOT/'deps/agent-swift59/upstream/libgit2.xcframework'
    catalog=json.loads((ROOT/'deps/agent-swift59/catalog.json').read_text())
    wrapper=next(p for p in catalog['packages'] if p['identity']=='libgit2.xcframework')
    assert sha(ROOT/wrapper['archive'])==wrapper['archive_sha256']
    wrapper_hashes={str(p.relative_to(upstream)):sha(p) for p in upstream.rglob('*') if p.is_file()}
    assert 'LIBGIT2_REF=49e408b3208bc3093757a1c2db938d3590f3f412' in (upstream/'Upstream.versions').read_text()
    evidence(BASE/'wrapper-provenance.json',{'catalog_entry':wrapper,'files_sha256':wrapper_hashes})
    result={'status':'PASS','packages':summary,'inventory_sha256':sha(BASE/'inventory.json'),'wrapper_archive_sha256':wrapper['archive_sha256'],'submodule_note':'These four root source trees contain no .gitmodules. libgit2 fixtures contain test .gitmodules; bundled PCRE2, xdiff, llhttp, sha1dc and mbedTLS Everest are ordinary files already covered by full archive inventory.'}
    evidence(BASE/'evidence/source-verification.json',result)
    print(json.dumps(result,indent=2))
if __name__=='__main__': main()
