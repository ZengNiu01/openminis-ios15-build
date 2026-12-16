#!/usr/bin/env python3
"""Build the four precisely locked C libraries with explicit compiler argv.
Linux execution validates real source; iOS mode is an unverified device port.
Never downloads an SDK/artifact or invokes xcrun, xcodebuild, libtool or lipo.
"""
import argparse, hashlib, json, os, plistlib, re, shlex, shutil, subprocess, sys
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
BASE=ROOT/'deps/local-swift59'
def digest(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def invoke(argv,log,cwd=None):
 log.write('$ '+shlex.join([str(x) for x in argv])+'\n');log.flush()
 subprocess.run([str(x) for x in argv],cwd=cwd,stdout=log,stderr=subprocess.STDOUT,check=True)
def plan(args):
 sdk=Path(args.sdk).resolve() if args.sdk else None
 cc=Path(args.cc).resolve();ar=Path(args.ar).resolve()
 if not cc.is_file() or not ar.is_file():raise ValueError('absolute compiler and archiver must exist')
 if args.mode=='ios':
  if sdk is None or not (sdk/'usr/include/stdlib.h').is_file():raise ValueError('iOS mode requires a real SDK with usr/include/stdlib.h')
  if not re.fullmatch(r'arm64(?:e)?-apple-ios(?:16\.[0-9]+(?:\.[0-9]+)?)',args.target):raise ValueError('explicit iOS 16 arm64/arm64e target required')
  for path in ['usr/include/zlib.h','usr/include/bzlib.h','usr/include/iconv.h','usr/include/libxml2/libxml/parser.h','usr/include/CommonCrypto/CommonDigest.h','usr/lib/libz.tbd','usr/lib/libbz2.tbd','usr/lib/libiconv.tbd','usr/lib/libxml2.tbd']:
   if not (sdk/path).is_file():raise ValueError('required SDK input missing: '+path)
 out=Path(args.output).resolve();work=out/'work';prefix=out/'prefix'
 flags=['-O1','-fPIC']
 common=['-G','Ninja','-DCMAKE_BUILD_TYPE=Release','-DCMAKE_C_COMPILER='+str(cc),'-DCMAKE_AR='+str(ar),'-DCMAKE_INSTALL_PREFIX='+str(prefix),'-DCMAKE_INSTALL_LIBDIR=lib','-DCMAKE_BUILD_WITH_INSTALL_RPATH=OFF','-DCMAKE_OBJECT_PATH_MAX=128','-DCMAKE_POLICY_VERSION_MINIMUM=3.10']
 if args.mode=='ios':
  flags+=['-target',args.target,'-isysroot',str(sdk)]
  # Generic avoids CMake's Apple host developer-tool discovery. Every feature
  # probe still compiles/links using the exact iOS compiler and SDK flags.
  common+=['-DCMAKE_SYSTEM_NAME=Generic','-DCMAKE_SYSTEM_PROCESSOR=arm64','-DCMAKE_FIND_ROOT_PATH='+str(sdk)+';'+str(prefix),'-DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER','-DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY','-DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY','-DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY']
 common+=['-DCMAKE_C_FLAGS='+shlex.join(flags),'-DCMAKE_C_FLAGS_RELEASE=-O1 -DNDEBUG']
 recipes=[('xz','xz',['-DBUILD_SHARED_LIBS=OFF','-DCMAKE_C_VISIBILITY_PRESET=hidden','-DXZ_NLS=OFF','-DXZ_DOC=OFF','-DXZ_TOOL_XZ=OFF','-DXZ_TOOL_XZDEC=OFF','-DXZ_TOOL_LZMADEC=OFF','-DXZ_TOOL_LZMAINFO=OFF','-DXZ_TOOL_SCRIPTS=OFF','-DBUILD_TESTING=OFF']),('zstd','zstd/build/cmake',['-DCMAKE_C_VISIBILITY_PRESET=hidden','-DZSTD_BUILD_STATIC=ON','-DZSTD_BUILD_SHARED=OFF','-DZSTD_BUILD_PROGRAMS=OFF','-DZSTD_BUILD_TESTS=OFF','-DZSTD_LEGACY_SUPPORT=OFF','-DZSTD_MULTITHREAD_SUPPORT=OFF','-DBUILD_TESTING=OFF']),('lz4','lz4/build/cmake',['-DCMAKE_C_VISIBILITY_PRESET=hidden','-DBUILD_SHARED_LIBS=OFF','-DBUILD_STATIC_LIBS=ON','-DLZ4_BUILD_CLI=OFF','-DLZ4_BUILD_LEGACY_LZ4C=OFF','-DBUILD_TESTING=OFF','-DCMAKE_C_FLAGS='+shlex.join(flags+['-DLZ4LIB_VISIBILITY=','-DLZ4FLIB_VISIBILITY='])])]
 archive=['-DBUILD_SHARED_LIBS=OFF','-DENABLE_TEST=OFF','-DENABLE_TAR=OFF','-DENABLE_CPIO=OFF','-DENABLE_CAT=OFF','-DENABLE_UNZIP=OFF','-DHAVE_FORK=0','-DHAVE_VFORK=0','-DHAVE_POSIX_SPAWNP=0','-DENABLE_LIBB2=OFF','-DENABLE_LZO=OFF','-DENABLE_EXPAT=OFF','-DENABLE_PCREPOSIX=OFF','-DENABLE_PCRE2POSIX=OFF','-DENABLE_LIBGCC=OFF','-DENABLE_MBEDTLS=OFF','-DENABLE_NETTLE=OFF','-DENABLE_ZLIB=ON','-DENABLE_BZip2=ON','-DENABLE_LZMA=ON','-DENABLE_LZ4=ON','-DENABLE_ZSTD=ON','-DENABLE_LIBXML2=ON','-DENABLE_ICONV=ON','-DLIBLZMA_INCLUDE_DIR='+str(prefix/'include'),'-DLIBLZMA_LIBRARY='+str(prefix/'lib/liblzma.a'),'-DZSTD_INCLUDE_DIR='+str(prefix/'include'),'-DZSTD_LIBRARY='+str(prefix/'lib/libzstd.a'),'-DLZ4_INCLUDE_DIR='+str(prefix/'include'),'-DLZ4_LIBRARY='+str(prefix/'lib/liblz4.a')]
 if args.mode=='ios':
  archive+=['-DENABLE_OPENSSL=OFF','-DLIBXML2_INCLUDE_DIR='+str(sdk/'usr/include/libxml2'),'-DLIBXML2_LIBRARY='+str(sdk/'usr/lib/libxml2.tbd'),'-DZLIB_INCLUDE_DIR='+str(sdk/'usr/include'),'-DZLIB_LIBRARY='+str(sdk/'usr/lib/libz.tbd'),'-DBZIP2_INCLUDE_DIR='+str(sdk/'usr/include'),'-DBZIP2_LIBRARIES='+str(sdk/'usr/lib/libbz2.tbd'),'-DICONV_INCLUDE_DIR='+str(sdk/'usr/include'),'-DICONV_LIBRARY='+str(sdk/'usr/lib/libiconv.tbd')]
  for a in ['MD5','SHA1','SHA256','SHA384','SHA512']:archive+=['-DARCHIVE_CRYPTO_'+a+'=1','-DARCHIVE_CRYPTO_'+a+'_LIBSYSTEM=1']
 else:archive+=['-DENABLE_OPENSSL=ON']
 recipes += [('libarchive','libarchive',archive)]
 commands=[]
 for name,source,options in recipes:
  commands += [[args.cmake,'-S',str(BASE/'native-sources'/source),'-B',str(work/name),*common,*options],[args.cmake,'--build',str(work/name),'--parallel',str(args.jobs),'--target','install']]
 commands += [[args.cmake,'-S',str(BASE/'libarchive.xcframework/Vendor'),'-B',str(work/'filter-fork'),*common],[args.cmake,'--build',str(work/'filter-fork'),'--parallel',str(args.jobs),'--target','install']]
 return {'commands':commands,'cc':str(cc),'ar':str(ar),'flags':flags,'output':str(out),'sdk':str(sdk) if sdk else None,'mode':args.mode,'target':args.target if args.mode=='ios' else None,'apple_sdk_build_verified':False}
def verify_inputs():
 lock=json.loads((BASE/'NATIVE-SOURCE-LOCK.json').read_text())
 for package in lock['sources']:
  for f in package['files']:
   p=BASE/'native-sources'/package['name']/f['path']
   if 'sha256' in f and digest(p)!=f['sha256']:raise ValueError('source hash mismatch: '+str(p))
 return [{'name':p['name'],'revision':p['revision'],'archive_sha256':p['archive_sha256']} for p in lock['sources']]
def main():
 ap=argparse.ArgumentParser(description=__doc__);ap.add_argument('--mode',choices=['linux','ios'],required=True);ap.add_argument('--cc',required=True);ap.add_argument('--ar',required=True);ap.add_argument('--sdk');ap.add_argument('--target',default='arm64-apple-ios16.0');ap.add_argument('--cmake',default='cmake');ap.add_argument('--jobs',type=int,default=2);ap.add_argument('--output',required=True);ap.add_argument('--plan-only',action='store_true');a=ap.parse_args();p=plan(a)
 out=Path(p['output']);out.mkdir(parents=True,exist_ok=True);(out/'argv-plan.json').write_text(json.dumps(p,indent=2)+'\n')
 if a.plan_only:print(json.dumps(p,indent=2));return
 sources=verify_inputs();prefix=out/'prefix';work=out/'work'
 with (out/'build.log').open('a') as log:
  for command in p['commands']:invoke(command,log)
  # Each archive is extracted into a separate directory; prefixed member names
  # avoid collision. llvm-ar supports both GNU host and Darwin object archives.
  members=[]
  for lib in ['archive','lzma','zstd','lz4','archive_filter_fork_stub']:
   archive=prefix/'lib'/('lib'+lib+'.a');directory=work/('merge-'+lib);directory.mkdir(exist_ok=True)
   invoke([p['ar'],'x',archive],log,cwd=directory)
   for f in sorted(directory.iterdir()):
    if f.is_file():
     new=f.with_name(lib+'__'+f.name)
     if f!=new:f.rename(new)
     members.append(new)
  dest=out/'artifact';(dest/'lib').mkdir(parents=True,exist_ok=True);(dest/'include').mkdir(exist_ok=True)
  merged=dest/'lib/libarchive.a'
  if merged.exists():merged.unlink()
  invoke([p['ar'],*(['--format=darwin'] if a.mode=='ios' else []),'rcs',merged,*members],log)
  for header in ['archive.h','archive_entry.h']:shutil.copyfile(prefix/'include'/header,dest/'include'/header)
  (dest/'include/module.modulemap').write_text('module libarchive {\n    header "archive.h"\n    header "archive_entry.h"\n    export *\n}\n')
  config=(work/'libarchive/config.h').read_text()
  for macro in ['HAVE_LIBLZMA','HAVE_LZ4_H','HAVE_ZSTD_H','HAVE_ZLIB_H','HAVE_BZLIB_H','HAVE_LIBXML_XMLREADER_H']:
   if not re.search(r'^#define '+macro+r' 1$',config,re.M):raise ValueError('required feature not built: '+macro)
  # Also emit a genuine single-slice XCFramework for explicit local SwiftPM
  # artifact consumption, never claimed to be a pure SwiftPM C source graph.
  if a.mode=='ios':
   xc=out/'libarchive.xcframework';sl=xc/'ios-arm64';(sl/'Headers').mkdir(parents=True,exist_ok=True)
   shutil.copyfile(merged,sl/'libarchive.a')
   for h in (dest/'include').iterdir():shutil.copyfile(h,sl/'Headers'/h.name)
   info={'CFBundlePackageType':'XFWK','XCFrameworkFormatVersion':'1.0','AvailableLibraries':[{'LibraryIdentifier':'ios-arm64','LibraryPath':'libarchive.a','HeadersPath':'Headers','SupportedArchitectures':['arm64e' if a.target.startswith('arm64e') else 'arm64'],'SupportedPlatform':'ios'}]}
   (xc/'Info.plist').write_bytes(plistlib.dumps(info))
  artifacts=[{'path':str(f.relative_to(out)),'sha256':digest(f),'size':f.stat().st_size} for f in sorted(dest.rglob('*')) if f.is_file()]
  manifest={'mode':a.mode,'target':p['target'],'sources':sources,'artifacts':artifacts,'compiler':subprocess.check_output([p['cc'],'--version'],text=True).splitlines()[0],'argv_plan_sha256':digest(out/'argv-plan.json'),'generated_config_sha256':digest(work/'libarchive/config.h'),'source_recipe_completed':True,'runtime_tests_executed':False,'apple_sdk_build_verified':False,'pure_swiftpm_source_graph':False,'system_link_libraries':['z','bz2','iconv','xml2']+(['crypto'] if a.mode=='linux' else [])}
  (out/'artifact-manifest.json').write_text(json.dumps(manifest,indent=2)+'\n');print(json.dumps(manifest,indent=2))
if __name__=='__main__':
 try:main()
 except (ValueError,subprocess.CalledProcessError) as e:print(str(e),file=sys.stderr);sys.exit(2)
