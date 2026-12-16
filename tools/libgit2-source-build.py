#!/usr/bin/env python3
"""Offline source builds: Linux TLS/SSH closure, or SDK-based iOS cross compile."""
import argparse,json,os,pathlib,shutil,subprocess,sys
ROOT=pathlib.Path(__file__).resolve().parents[1]
BASE=ROOT/'deps/libgit2-source'
def run(cmd):
    print('+ '+' '.join(map(str,cmd)),flush=True)
    subprocess.run(list(map(str,cmd)),check=True)
def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('mode',choices=['linux','ios'])
    p.add_argument('--jobs',type=int,default=2)
    p.add_argument('--output',type=pathlib.Path,default=ROOT.parent/'completion-1556/libgit2-build',help='build root outside the source deliverable')
    p.add_argument('--sdk',type=pathlib.Path,help='existing iPhoneOS SDK directory, no download')
    p.add_argument('--arch',default='arm64',choices=['arm64','arm64e'])
    p.add_argument('--target',default='15.0')
    p.add_argument('--clang',default=shutil.which('clang'))
    p.add_argument('--ar',default=shutil.which('llvm-ar') or shutil.which('ar'))
    p.add_argument('--ranlib',default=shutil.which('llvm-ranlib') or shutil.which('ranlib'))
    p.add_argument('--ld',default=shutil.which('ld64.lld'))
    p.add_argument('--configure-only',action='store_true')
    a=p.parse_args()
    if a.mode=='ios':
        if not a.sdk or not (a.sdk/'usr/include').is_dir() or not (a.sdk/'System/Library/Frameworks/Security.framework').exists():
            p.error('iOS requires --sdk /path/to/iPhoneOS.sdk with headers and Security framework; Apple SDK absent; no iOS build attempted')
        if not a.ar or 'llvm' not in pathlib.Path(a.ar).name or not a.ranlib or 'llvm' not in pathlib.Path(a.ranlib).name:
            p.error('iOS requires LLVM llvm-ar and llvm-ranlib; host GNU archive tools are not Mach-O tools')
        if not a.ld: p.error('iOS requires --ld /path/to/ld64.lld for final consumer linking')
    output=a.output.resolve()
    if output==ROOT or ROOT in output.parents:
        p.error('--output must be outside the project source tree')
    work=output / (a.mode if a.mode=='linux' else f'ios-{a.arch}')
    prefix=work/'prefix'; work.mkdir(parents=True,exist_ok=True)
    common=['-G','Ninja','-DCMAKE_BUILD_TYPE=Release',f'-DCMAKE_C_COMPILER={a.clang}',f'-DCMAKE_INSTALL_PREFIX={prefix}','-DCMAKE_POSITION_INDEPENDENT_CODE=ON','-DCMAKE_INSTALL_LIBDIR=lib','-DBUILD_SHARED_LIBS=OFF']
    if a.mode=='ios':
        tc=work/'ios-toolchain.cmake'
        tc.write_text('\n'.join([f'set(CMAKE_SYSTEM_NAME iOS)',f'set(CMAKE_SYSTEM_PROCESSOR {a.arch})',f'set(CMAKE_OSX_SYSROOT "{a.sdk.resolve()}")',f'set(CMAKE_OSX_ARCHITECTURES {a.arch})',f'set(CMAKE_OSX_DEPLOYMENT_TARGET {a.target})',f'set(CMAKE_C_COMPILER_TARGET {a.arch}-apple-ios{a.target})',f'set(CMAKE_AR "{a.ar}")',f'set(CMAKE_RANLIB "{a.ranlib}")',f'set(CMAKE_LINKER "{a.ld}")','set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)',f'set(CMAKE_FIND_ROOT_PATH "{a.sdk.resolve()}")','set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)','set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)','set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)','set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)'])+'\n')
        # Explicit LLVM archive rules avoid Apple's libtool; no Xcode tools.
        rules=work/'llvm-static-rules.cmake'
        rules.write_text('set(CMAKE_C_ARCHIVE_CREATE "<CMAKE_AR> qc <TARGET> <OBJECTS>")\nset(CMAKE_C_ARCHIVE_APPEND "<CMAKE_AR> q <TARGET> <OBJECTS>")\nset(CMAKE_C_ARCHIVE_FINISH "<CMAKE_RANLIB> <TARGET>")\n')
        common += [f'-DCMAKE_TOOLCHAIN_FILE={tc}',f'-DCMAKE_USER_MAKE_RULES_OVERRIDE={rules}']
    def build(name,args):
        b=work/name
        # zlib's upstream CMake renames zconf.h in its source tree. Build a copy
        # so the acquired source inventory remains byte-for-byte verifiable.
        src=BASE/'src'/name
        if name=='zlib':
            src=work/'source-zlib'
            if not src.exists(): shutil.copytree(BASE/'src'/name,src,symlinks=True)
        run(['cmake','-S',src,'-B',b,*common,*args])
        if not a.configure_only: run(['cmake','--build',b,'--target','install','--parallel',a.jobs])
    if a.mode=='linux':
        build('zlib',['-DZLIB_BUILD_EXAMPLES=OFF'])
        build('mbedtls',['-DENABLE_PROGRAMS=OFF','-DENABLE_TESTING=OFF','-DUSE_SHARED_MBEDTLS_LIBRARY=OFF','-DUSE_STATIC_MBEDTLS_LIBRARY=ON'])
        build('libssh2',['-DCRYPTO_BACKEND=mbedTLS',f'-DMBEDTLS_INCLUDE_DIR={prefix}/include',f'-DMBEDCRYPTO_LIBRARY={prefix}/lib/libmbedcrypto.a','-DBUILD_STATIC_LIBS=ON','-DBUILD_TESTING=OFF','-DBUILD_EXAMPLES=OFF','-DENABLE_ZLIB_COMPRESSION=ON',f'-DZLIB_INCLUDE_DIR={prefix}/include',f'-DZLIB_LIBRARY={prefix}/lib/libz.a'])
        args=['-DUSE_HTTPS=mbedTLS','-DUSE_SSH=libssh2','-DUSE_SHA256=mbedTLS','-DREGEX_BACKEND=builtin','-DCERT_LOCATION=/etc/ssl/certs/ca-certificates.crt',f'-DMBEDTLS_INCLUDE_DIR={prefix}/include',f'-DMBEDTLS_LIBRARY={prefix}/lib/libmbedtls.a',f'-DMBEDX509_LIBRARY={prefix}/lib/libmbedx509.a',f'-DMBEDCRYPTO_LIBRARY={prefix}/lib/libmbedcrypto.a',f'-DLIBSSH2_INCLUDE_DIR={prefix}/include',f'-DLIBSSH2_LIBRARY={prefix}/lib/libssh2.a',f'-DZLIB_INCLUDE_DIR={prefix}/include',f'-DZLIB_LIBRARY={prefix}/lib/libz.a','-DBUILD_TESTS=OFF']
        # Prevent libgit2's pkg-config-first SSH detection from selecting host libssh2.
        os.environ['PKG_CONFIG_LIBDIR']=str(prefix/'lib/pkgconfig')
        os.environ['PKG_CONFIG_PATH']=str(prefix/'lib/pkgconfig')
    else:
        sdk=a.sdk.resolve()
        args=['-DUSE_HTTPS=SecureTransport','-DUSE_SSH=exec','-DUSE_SHA256=CommonCrypto','-DREGEX_BACKEND=regcomp','-DBUILD_TESTS=OFF',f'-DZLIB_INCLUDE_DIR={sdk}/usr/include',f'-DZLIB_LIBRARY={sdk}/usr/lib/libz.tbd']
    build('libgit2',[f'-DCMAKE_PREFIX_PATH={prefix}',*args,'-DUSE_SHA1=CollisionDetection','-DUSE_NTLMCLIENT=OFF','-DUSE_GSSAPI=OFF','-DUSE_HTTP_PARSER=builtin','-DUSE_BUNDLED_ZLIB=OFF','-DBUILD_CLI=OFF','-DBUILD_EXAMPLES=OFF','-DBUILD_FUZZERS=OFF'])
    if not a.configure_only:
        if a.mode=='ios':
            (prefix/'include/module.modulemap').write_text('module libgit2 {\n header "git2.h"\n link "git2"\n link "z"\n link "iconv"\n link framework "CoreFoundation"\n link framework "Security"\n export *\n}\n')
        (work/'build-result.json').write_text(json.dumps({'mode':a.mode,'prefix':str(prefix),'https':True,'ssh':'libssh2' if a.mode=='linux' else 'exec','device_build':False,'note':'static source library build; no signing/device execution claimed'},indent=2)+'\n')
if __name__=='__main__': main()
