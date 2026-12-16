#!/usr/bin/env python3
"""Build Minis's patched FFmpeg 6.1.2 frameworks on native Darwin arm64.
No downloads, Xcode invocation, signing or installation. Plan is not a build.
"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shlex
import shutil
import struct
import subprocess
import sys
import tarfile
import tempfile

VERSION = '6.1.2'
LIBS = ('avcodec', 'avformat', 'avutil', 'avfilter', 'swresample', 'swscale')
TOOLS = ('ffmpeg', 'ffmpeg_dec', 'ffmpeg_demux', 'ffmpeg_enc', 'ffmpeg_filter', 'ffmpeg_hw', 'ffmpeg_mux', 'ffmpeg_mux_init', 'ffmpeg_opt', 'objpool', 'sync_queue', 'thread_queue', 'cmdutils', 'opt_common')
PATCHES = {
 '0001-ffmpeg-reset-statics.patch': 'fa6d01185e5d0085786194754fcc916594751a51b40c93b23d6c9247ce006f9e',
 'fftools_stdio_redirect.c': '838803f47da1e9d940d7d260ce7cbc24ebd30560bed5ac7ceb447f61f5937feb',
 'fftools_stdio_redirect.h': '366a05edb0a8a015ebdd0289063d9ab52c6c7e8759eb1497d44999c06eeea4fb'}
REQUIRED = set(('ffmpeg_main ffmpeg_reset_statics noff_stdout_fd noff_stderr_fd noff_av_log_redirect_start noff_av_log_redirect_stop nb_input_files nb_output_files input_files output_files filtergraphs nb_filtergraphs stats_period stdin_interaction audio_drift_threshold dts_delta_threshold dts_error_threshold frame_drop_threshold do_benchmark do_benchmark_all do_hex_dump do_pkt_dump copy_ts start_at_zero copy_tb debug_ts exit_on_error abort_on_flags print_stats max_error_rate filter_complex_nbthreads vstats_version auto_conversion_filters do_psnr ignore_unknown_streams copy_unknown_streams recast_media hide_banner vstats_file vstats_filename progress_avio filter_nbthreads filter_hw_device sdp_filename nb_output_dumped').split())

class Blocked(RuntimeError): pass

def need(value, message):
    if not value: raise Blocked(message)

def digest(path):
    h = hashlib.sha256()
    with Path(path).open('rb') as stream:
        for part in iter(lambda: stream.read(1048576), b''): h.update(part)
    return h.hexdigest()

def tool(key, fallback):
    value = shlex.split(os.environ.get(key, fallback)); need(value, 'Empty tool '+key); return value

def execute(args, cwd=None, capture=False):
    print('+ '+shlex.join([str(x) for x in args]), flush=True)
    try: return subprocess.run([str(x) for x in args], cwd=cwd, check=True, capture_output=capture, text=True)
    except (OSError, subprocess.CalledProcessError) as error:
        detail = getattr(error, 'stderr', None) or str(error)
        raise Blocked('Command failed: '+detail[-8000:]) from error

def safe_destination(path, root):
    need(path.is_relative_to(root), 'Output escaped repository')
    for item in [path]+list(path.parents):
        if item == root: break
        need(not item.is_symlink(), 'Refusing output symlink '+str(item))

def extract_verified(archive, expected, target):
    need(re.fullmatch('[0-9a-fA-F]{64}', expected or '') is not None, '--sha256 must be an independently verified 64-hex archive digest')
    need(Path(archive).is_file() and digest(archive) == expected.lower(), 'FFmpeg archive SHA-256 mismatch or missing file')
    target.mkdir()
    total = 0
    with tarfile.open(archive, 'r:*') as stream:
        count = 0
        for member in stream:
            name = Path(member.name)
            need(not name.is_absolute() and '..' not in name.parts and '\\' not in member.name and '\x00' not in member.name, 'Unsafe source archive pathname')
            need(name.parts and name.parts[0] == 'ffmpeg-'+VERSION, 'Source archive must have ffmpeg-6.1.2/ root')
            need(member.isdir() or member.isfile(), 'Source archive links/devices/special files are refused')
            count += 1; total += member.size
            need(count <= 50000 and total <= 512*1024*1024, 'Source archive exceeds extraction limits')
            out = target / name
            if member.isdir(): out.mkdir(parents=True, exist_ok=True); continue
            need(not out.exists(), 'Duplicate source archive file')
            out.parent.mkdir(parents=True, exist_ok=True)
            with stream.extractfile(member) as src, out.open('xb') as dest: shutil.copyfileobj(src, dest)
            out.chmod(0o755 if member.mode & 0o111 else 0o644)
    source = target / ('ffmpeg-'+VERSION)
    need((source/'RELEASE').read_text().strip() == VERSION, 'Wrong FFmpeg RELEASE')
    need((source/'configure').is_file() and (source/'fftools/ffmpeg.c').is_file(), 'Incomplete FFmpeg source')
    return source

def read_macho(path):
    data=Path(path).read_bytes()
    need(len(data)>=32 and data[:4]==b'\xcf\xfa\xed\xfe', 'Expected thin arm64 Mach-O: '+str(path))
    cpu,subtype,kind,ncmds=struct.unpack_from('<IIII',data,4)
    need(cpu==0x100000c and kind==6, 'Framework binary must be arm64 MH_DYLIB')
    identity=None; loads=[]; platform_ok=False; offset=32
    for _ in range(ncmds):
        need(offset+8<=len(data),'Truncated Mach-O command')
        cmd,size=struct.unpack_from('<II',data,offset)
        need(size>=8 and offset+size<=len(data),'Malformed Mach-O command')
        if cmd==0x32:
            need(size>=24,'Invalid build-version command'); platform_ok=struct.unpack_from('<I',data,offset+8)[0]==2
            need(platform_ok,'Framework uses non-iOS platform')
        if cmd==0x25: platform_ok=True
        need(cmd not in (0x24,0x2f,0x30),'Framework targets wrong Apple OS')
        if cmd in (0xc,0xd,0x80000018,0x8000001f,0x80000023):
            position=struct.unpack_from('<I',data,offset+8)[0]
            need(24<=position<size,'Malformed dylib name offset')
            value=data[offset+position:offset+size].split(b'\0',1)[0].decode('utf8')
            if cmd==0xd: identity=value
            else: loads.append(value)
        offset+=size
    need(platform_ok and identity,'Framework missing iOS platform/install ID')
    return identity,loads

class Builder:
    def __init__(self,args):
        self.args=args; self.root=Path(args.repo).resolve(); self.work=self.root/'deps/.apelin-ffmpeg'
        self.sdk=Path(args.sdkroot or os.environ.get('SDKROOT','/__SDKROOT_REQUIRED__')).resolve()
        self.cc=tool('CC','clang'); self.ar=tool('AR','ar'); self.ranlib=tool('RANLIB','ranlib')
        self.nm=tool('NM','nm'); self.strip=tool('STRIP','strip')
        self.names=tool('INSTALL_NAME_TOOL','install_name_tool')
        self.flags=['-target','arm64-apple-ios'+args.min_ios,'-isysroot',str(self.sdk),'-fPIC']
        self.lame=Path(args.lame_prefix).resolve() if args.lame_prefix else self.root/'deps/lame-build'

    def configure(self,source,prefix):
        cflags=self.flags+['-Oz','-DCONFIG_FFMPEG_MAIN=1','-I'+str(self.lame/'include')]
        ldflags=self.flags+['-L'+str(self.lame/'lib'),'-Wl,-headerpad_max_install_names']
        return ['sh',str(source/'configure'),'--prefix='+str(prefix),'--enable-cross-compile','--arch=arm64','--target-os=darwin',
                '--cc='+shlex.join(self.cc),'--ld='+shlex.join(self.cc),'--ar='+shlex.join(self.ar),
                '--ranlib='+shlex.join(self.ranlib),'--nm='+shlex.join(self.nm),'--strip='+shlex.join(self.strip),
                '--sysroot='+str(self.sdk),'--extra-cflags='+shlex.join(cflags),'--extra-ldflags='+shlex.join(ldflags),
                '--enable-pic','--enable-videotoolbox','--enable-audiotoolbox','--enable-hwaccel=h264_videotoolbox',
                '--enable-hwaccel=hevc_videotoolbox','--enable-libmp3lame','--enable-shared','--disable-static',
                '--disable-programs','--disable-doc','--disable-debug','--enable-optimizations','--enable-small',
                '--disable-avdevice','--disable-postproc','--enable-network','--enable-securetransport',
                '--disable-devices','--disable-protocols']+['--enable-protocol='+x for x in ('file','pipe','http','https','hls','tcp','tls')]+[
                '--enable-demuxer=hls','--disable-filter=scale_vt','--disable-metal','--disable-autodetect',
                '--disable-gpl','--disable-nonfree','--install-name-dir=@rpath']

    def plan(self):
        return {'mode':'plan','buildPerformed':False,'buildSucceeded':False,'version':VERSION,
                'configure':self.configure(Path('<verified-source>'),Path('<native-stage>/install')),
                'fftoolsSources':[x+'.c' for x in TOOLS]+['fftools_stdio_redirect.c'],
                'frameworks':['FFmpeg']+['lib'+x for x in LIBS],
                'requiredExports':sorted(REQUIRED),'metal':'explicitly disabled, not silently autodetected',
                'ffprobe':'Not an in-process API in original Minis; no ffprobe_main is invented.',
                'unsigned':True,'sourceRequirement':'--source archive --sha256 independent_digest; no download',
                'validation':'native Darwin arm64 build only; real iOS build remains unverified until executed'}

    def preflight(self):
        need(sys.platform=='darwin' and platform.machine().lower() in ('arm64','aarch64'),'--build needs native Darwin arm64, not Alpine/iSH Linux')
        need((self.sdk/'usr/include').is_dir() and (self.sdk/'System/Library/Frameworks').is_dir(),'SDKROOT must be complete iPhoneOS device SDK')
        for cmd in (self.cc,self.ar,self.ranlib,self.nm,self.strip,self.names,['make'],['patch'],['sh']):
            need(shutil.which(cmd[0]),'Missing native tool '+cmd[0])
        need(self.args.source and self.args.sha256,'--build requires --source local archive and --sha256')
        need(re.fullmatch('[0-9a-fA-F]{64}',self.args.sha256 or '') is not None,'Invalid archive SHA-256')
        for name,expected in PATCHES.items():
            path=self.root/'deps/ffmpeg-patch'/name
            need(path.is_file() and digest(path)==expected,'Local patch/redirect hash mismatch: '+name)
        helper=self.root/'deps/apelin-native.py'; need(helper.is_file(),'Missing native LAME archive validator')
        spec=importlib.util.spec_from_file_location('ffmpeg_native_validator',helper); module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
        module.validate_archive(self.lame/'lib/libmp3lame.a')
        need((self.lame/'include/lame/lame.h').is_file(),'LAME headers missing; run native lame stage first')
        for path in (self.work,self.root/'deps/frameworks'):
            safe_destination(path,self.root)
        self.work.mkdir(parents=True,exist_ok=True)
        return module

    def patch(self,source):
        patch=self.root/'deps/ffmpeg-patch/0001-ffmpeg-reset-statics.patch'
        for dry in (True,False):
            args=['patch','-p1','--batch','--forward']+(['--dry-run'] if dry else [])
            print('+ '+shlex.join(args)+' < '+str(patch),flush=True)
            with patch.open('rb') as stream:
                result=subprocess.run(args,cwd=source,stdin=stream,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
            need(result.returncode==0,'Fresh FFmpeg source does not accept pinned reset-statics patch: '+result.stderr.decode(errors='replace'))
        file=source/'fftools/ffmpeg.c';text=file.read_text()
        text,count=re.subn(r'^int main\(int argc, char \*\*argv\)', 'int ffmpeg_main(int argc, char **argv)',text,flags=re.M)
        need(count==1,'Expected exactly one original ffmpeg main definition')
        need('void ffmpeg_reset_statics(void)' in text,'Reset-statics patch missing after application')
        file.write_text(text)
        for name in ('fftools_stdio_redirect.c','fftools_stdio_redirect.h'):
            shutil.copy2(self.root/'deps/ffmpeg-patch'/name,source/'fftools'/name)

    def compile_fftools(self,source,prefix,stage):
        directory=stage/'fftools-objects';directory.mkdir()
        flags=self.flags+['-I'+str(source),'-I'+str(prefix/'include'),'-DCONFIG_FFMPEG_MAIN=1','-Oz','-fvisibility=default']
        objects=[]
        for name in TOOLS+('fftools_stdio_redirect',):
            obj=directory/(name+'.o')
            redirect=[] if name=='fftools_stdio_redirect' else ['-include',str(source/'fftools/fftools_stdio_redirect.h')]
            execute(self.cc+flags+redirect+['-c',str(source/'fftools'/(name+'.c')),'-o',str(obj)],cwd=source)
            objects.append(obj)
        archive=stage/'libfftools.a'
        execute(self.ar+['rcs',str(archive)]+[str(x) for x in objects]); execute(self.ranlib+[str(archive)])
        return archive

    def plist(self,directory,name):
        info={'CFBundleDevelopmentRegion':'en','CFBundleExecutable':name,'CFBundleIdentifier':'org.ffmpeg.'+name,
              'CFBundleInfoDictionaryVersion':'6.0','CFBundleName':name,'CFBundlePackageType':'FMWK',
              'CFBundleShortVersionString':VERSION,'CFBundleVersion':VERSION,'MinimumOSVersion':self.args.min_ios,
              'CFBundleSupportedPlatforms':['iPhoneOS']}
        (directory/'Info.plist').write_bytes(plistlib.dumps(info))

    def package(self,source,prefix,archive,stage):
        frameworks=stage/'frameworks';frameworks.mkdir()
        originals={};binaries={}
        for lib in LIBS:
            name='lib'+lib
            candidates=[p for p in (prefix/'lib').glob(name+'.*.dylib') if p.is_file() and not p.is_symlink()]
            need(len(candidates)==1,'Expected one versioned real '+name+' dylib; found '+str(candidates))
            old,_=read_macho(candidates[0]);originals[old]='@rpath/'+name+'.framework/'+name
            fw=frameworks/(name+'.framework');fw.mkdir()
            shutil.copy2(candidates[0],fw/name);binaries[name]=fw/name
            headers=prefix/'include'/name;need(headers.is_dir(),'Missing installed headers '+name)
            shutil.copytree(headers,fw/'Headers');self.plist(fw,name)
        for name,binary in binaries.items():
            execute(self.names+['-id','@rpath/'+name+'.framework/'+name,str(binary)])
            _,loads=read_macho(binary)
            for old in loads:
                if old in originals: execute(self.names+['-change',old,originals[old],str(binary)])
        umbrella=frameworks/'FFmpeg.framework';umbrella.mkdir();headers=umbrella/'Headers';headers.mkdir()
        for lib in LIBS: shutil.copytree(prefix/'include'/('lib'+lib),headers/('lib'+lib))
        (headers/'FFmpeg.h').write_text(UMBRELLA_HEADER)
        modules=umbrella/'Modules';modules.mkdir()
        (modules/'module.modulemap').write_text('framework module FFmpeg {\n umbrella header "FFmpeg.h"\n export *\n module * { export * }\n}\n')
        self.plist(umbrella,'FFmpeg')
        args=self.cc+self.flags+['-dynamiclib','-install_name','@rpath/FFmpeg.framework/FFmpeg','-Wl,-headerpad_max_install_names',
             '-o',str(umbrella/'FFmpeg'),'-Xlinker','-force_load','-Xlinker',str(archive)]
        for name,binary in binaries.items(): args+=['-Xlinker','-reexport_library','-Xlinker',str(binary)]
        for name in ('VideoToolbox','CoreMedia','CoreVideo','CoreFoundation','CoreServices','Security','AudioToolbox'):
            args+=['-framework',name]
        args+=['-lz','-lbz2','-liconv']
        execute(args)
        for old,new in originals.items():
            _,loads=read_macho(umbrella/'FFmpeg')
            if old in loads: execute(self.names+['-change',old,new,str(umbrella/'FFmpeg')])
        # Linking against rewritten dylibs should already use framework names;
        # inspect and fail if a build prefix, dylib name or bootstrap path leaks.
        expected={'@rpath/'+name+'.framework/'+name for name in ['FFmpeg']+list(binaries)}
        for name in ['FFmpeg']+list(binaries):
            binary=frameworks/(name+'.framework')/name;identity,loads=read_macho(binary)
            need(identity=='@rpath/'+name+'.framework/'+name,'Incorrect framework install identity')
            for load in loads:
                need(load in expected or load.startswith(('/usr/lib/','/System/Library/')),'Unexpected non-system dynamic dependency '+load)
            for license_name in ('COPYING.LGPLv2.1','COPYING.LGPLv3','LICENSE.md'):
                if (source/license_name).is_file(): shutil.copy2(source/license_name,binary.parent/license_name)
        symbols=execute(self.nm+['-g',str(umbrella/'FFmpeg')],capture=True).stdout
        exported=set()
        for line in symbols.splitlines():
            parts=line.split()
            if len(parts)>=2 and parts[-2].upper()!='U': exported.add(parts[-1].removeprefix('_'))
        missing=REQUIRED-exported
        need(not missing,'Umbrella missing required exported ABI: '+', '.join(sorted(missing)))
        need('main' not in exported,'Unexpected main export in embedded FFmpeg')
        return frameworks

    def build(self):
        validator=self.preflight()
        with tempfile.TemporaryDirectory(prefix='build-',dir=self.work) as directory:
            stage=Path(directory)
            # Compile/link an actual SDK probe, but do not sign or install it.
            probe=stage/'probe.c';probe.write_text('#include <TargetConditionals.h>\n#if !TARGET_OS_IPHONE || TARGET_OS_SIMULATOR\n#error iPhoneOS device SDK required\n#endif\nint main(void){return 0;}\n')
            execute(self.cc+self.flags+[str(probe),'-o',str(stage/'probe')])
            source=extract_verified(Path(self.args.source).resolve(),self.args.sha256,stage/'source')
            self.patch(source);prefix=stage/'install'
            execute(self.configure(source,prefix),cwd=source)
            configuration=(source/'config.h').read_text()
            for name,value in [('CONFIG_GPL',0),('CONFIG_NONFREE',0),('CONFIG_LIBMP3LAME',1),('CONFIG_VIDEOTOOLBOX',1),('CONFIG_SECURETRANSPORT',1)]:
                need(re.search(r'^#define '+name+r' '+str(value)+r'$',configuration,re.M),'FFmpeg configuration did not retain required '+name+'='+str(value))
            need('CONFIG_METAL 1' not in configuration,'Metal unexpectedly enabled without a verified toolchain')
            execute(['make','-j',str(self.args.jobs)],cwd=source);execute(['make','install'],cwd=source)
            archive=self.compile_fftools(source,prefix,stage);validator.validate_archive(archive)
            output=self.package(source,prefix,archive,stage)
            receipt={'version':VERSION,'buildSucceeded':True,'selectedDependencyOnly':True,'sourceSHA256':self.args.sha256.lower(),
                     'patchSHA256':PATCHES,'architecture':'arm64','platform':'iPhoneOS','minimumOS':self.args.min_ios,
                     'metal':False,'mp3lame':True,'signed':False,'ffprobe_main':False,
                     'frameworks':{p.name:digest(p/p.stem) for p in output.iterdir()},
                     'doesNotClaim':['Minis app build','device runtime test','code signing','deb packaging','installation']}
            destination=self.root/'deps/frameworks';safe_destination(destination,self.root);destination.mkdir(exist_ok=True)
            for framework in output.iterdir():
                target=destination/framework.name;safe_destination(target,self.root)
                if target.exists():
                    need(target.is_dir(),'Framework destination is not a directory');shutil.rmtree(target)
                os.replace(framework,target)
            (destination/'ffmpeg-native-build.json').write_text(json.dumps(receipt,indent=2)+'\n')
            return receipt

UMBRELLA_HEADER='''/* Minis patched FFmpeg 6.1.2, LGPL configuration. */
#ifndef FFMPEG_FRAMEWORK_H
#define FFMPEG_FRAMEWORK_H
#include "libavutil/avutil.h"
#include "libavutil/opt.h"
#include "libavutil/imgutils.h"
#include "libavutil/pixdesc.h"
#include "libavutil/hwcontext.h"
#include "libavutil/hwcontext_videotoolbox.h"
#include "libavcodec/avcodec.h"
#include "libavformat/avformat.h"
#include "libavfilter/avfilter.h"
#include "libswscale/swscale.h"
#include "libswresample/swresample.h"
#ifdef __cplusplus
extern "C" {
#endif
int ffmpeg_main(int argc, char **argv);
void ffmpeg_reset_statics(void);
#ifdef __cplusplus
}
#endif
#endif
'''

def main(argv=None):
    parser=argparse.ArgumentParser(description=__doc__)
    modes=parser.add_mutually_exclusive_group(required=True);modes.add_argument('--plan',action='store_true');modes.add_argument('--build',action='store_true')
    parser.add_argument('--repo',default=str(Path(__file__).resolve().parent.parent))
    parser.add_argument('--source',help='Local official ffmpeg-6.1.2 tar archive, not a shell script')
    parser.add_argument('--sha256',help='Independently verified SHA-256 of that archive')
    parser.add_argument('--sdkroot');parser.add_argument('--lame-prefix');parser.add_argument('--min-ios',default='16.0');parser.add_argument('--jobs',type=int,default=2)
    args=parser.parse_args(argv)
    try:
        need(re.fullmatch(r'\d+\.\d+(?:\.\d+)?',args.min_ios),'Invalid minimum iOS version')
        need(1<=args.jobs<=16,'--jobs must be 1..16')
        builder=Builder(args);need((builder.root/'deps').is_dir(),'Invalid Minis repository')
        print(json.dumps(builder.plan() if args.plan else builder.build(),indent=2));return 0
    except (RuntimeError,OSError,ValueError,tarfile.TarError,struct.error) as error:
        print(json.dumps({'buildSucceeded':False,'error':str(error),'note':'No full app/runtime success claimed. Previously published frameworks are not a success receipt for this invocation.'}),file=sys.stderr);return 2

if __name__=='__main__': raise SystemExit(main())
