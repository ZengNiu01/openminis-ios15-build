#!/usr/bin/env python3
"""Copy authoritative notices without modifying acquired sources."""
import hashlib,json,pathlib,shutil
ROOT=pathlib.Path(__file__).resolve().parents[1]
BASE=ROOT/'deps/libgit2-source'; DEST=BASE/'licenses'
NOTICES=[('libgit2','GPL-2.0-only WITH linking exception','src/libgit2/COPYING'),('PCRE2 10.47','BSD-3-Clause','src/libgit2/deps/pcre2/LICENCE.md'),('llhttp 9.2.1','MIT','src/libgit2/deps/llhttp/LICENSE-MIT'),('xdiff','LGPL-2.1-or-later; full text in libgit2 COPYING','src/libgit2/deps/xdiff/xdiff.h'),('sha1dc','MIT; full text in libgit2 COPYING','src/libgit2/src/util/hash/sha1dc/sha1.c'),('mbedTLS 2.28.10','Apache-2.0 OR GPL-2.0-or-later','src/mbedtls/LICENSE'),('Everest bundled in mbedTLS','Apache-2.0','src/mbedtls/3rdparty/everest/README.md'),('libssh2 1.11.1','BSD-3-Clause','src/libssh2/COPYING'),('zlib 1.3.1','Zlib','src/zlib/LICENSE')]
DEST.mkdir(exist_ok=True)
records=[]
for name,license,relative in NOTICES:
    source=BASE/relative; target=DEST/(name.split()[0]+'-'+source.name)
    shutil.copyfile(source,target)
    records.append(dict(name=name,license=license,source=relative,notice=str(target.relative_to(BASE)),sha256=hashlib.sha256(source.read_bytes()).hexdigest()))
wrapper=ROOT/'deps/agent-swift59/upstream/libgit2.xcframework/LICENSE'
shutil.copyfile(wrapper,DEST/'wrapper-LICENSE')
records.append(dict(name='Lakr233 wrapper',license='see original combined LICENSE',source=str(wrapper.relative_to(ROOT)),notice='licenses/wrapper-LICENSE',sha256=hashlib.sha256(wrapper.read_bytes()).hexdigest()))
(BASE/'licenses.json').write_text(json.dumps({'schema':1,'notices':records,'sdk_note':'Apple SDK zlib, iconv, Security, CommonCrypto, CoreFoundation are external SDK inputs, not vendored or relicensed.'},indent=2)+'\n')
print(json.dumps(records,indent=2))
