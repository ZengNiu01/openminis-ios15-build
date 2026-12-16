#!/usr/bin/env python3
"""Device-native dependency adapter. Plans are NOT successful builds.
No network, git, xcrun, Xcode, signing or installation is performed.
"""
import argparse
import ast
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shlex
import shutil
import sqlite3
import struct
import subprocess
import sys
import tarfile
import tempfile
import zipfile

ISH_COMMIT = '0fd17a135e78b7a0cf08a4f5831217bbb76ed22f'
STAGES = ('ish', 'lame', 'rootfs', 'ffmpeg')

class Blocked(RuntimeError):
    pass

def require(test, message):
    if not test:
        raise Blocked(message)

def sha256(path):
    h = hashlib.sha256()
    with Path(path).open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest()

def command(value, fallback):
    result = shlex.split(value or fallback)
    require(bool(result), 'Empty tool command')
    return result

def quote_meson(value):
    return "'" + str(value).replace('\\', '\\\\').replace("'", "\\'") + "'"

def meson_array(values):
    return '[' + ', '.join(quote_meson(x) for x in values) + ']'

def run(argv, cwd=None, env=None, capture=False):
    print('+ ' + shlex.join([str(x) for x in argv]), flush=True)
    try:
        return subprocess.run([str(x) for x in argv], cwd=cwd, env=env,
                              check=True, text=True, capture_output=capture)
    except (OSError, subprocess.CalledProcessError) as error:
        raise Blocked('Command failed: ' + str(error)) from error

def validate_elf(path):
    data = Path(path).read_bytes()
    require(len(data) >= 64 and data[:6] == b'\x7fELF\x02\x01', 'VDSO is not little-endian ELF64')
    kind, machine = struct.unpack_from('<HH', data, 16)
    require(kind == 3 and machine == 183, 'VDSO must be an AArch64 ELF shared object, not Mach-O')
    require(len(data) <= 8192, 'VDSO exceeds the pinned iSH VDSO_PAGES=2 allocation (8192 bytes)')

def archive_members(path):
    with Path(path).open('rb') as f:
        require(f.read(8) == b'!<arch>\n', 'Not a regular static archive: ' + str(path))
        while True:
            header = f.read(60)
            if not header:
                return
            require(len(header) == 60 and header[58:] == b'`\n', 'Malformed ar header')
            size = int(header[48:58].strip())
            data = f.read(size)
            require(len(data) == size, 'Truncated archive member')
            if size & 1:
                f.read(1)
            name = header[:16].decode('ascii').strip()
            if name.startswith('#1/'):
                count = int(name[3:]); name = data[:count].rstrip(b'\0').decode('utf8'); data = data[count:]
            if name in ('/', '//', '/SYM64/') or name.startswith('__.SYMDEF'):
                continue
            yield name, data

def validate_archive(path):
    count = 0
    for name, data in archive_members(path):
        require(len(data) >= 32 and data[:4] == b'\xcf\xfa\xed\xfe', 'Non-Mach-O arm64 object in ' + str(path) + ': ' + name)
        cpu, subtype, kind, ncmds = struct.unpack_from('<IIII', data, 4)
        require(cpu == 0x0100000c and kind == 1, 'Archive member is not arm64 MH_OBJECT: ' + name)
        offset = 32
        for _ in range(ncmds):
            require(offset + 8 <= len(data), 'Truncated Mach-O command')
            cmd, size = struct.unpack_from('<II', data, offset)
            require(size >= 8 and offset + size <= len(data), 'Invalid Mach-O command size')
            if cmd == 0x32:
                require(struct.unpack_from('<I', data, offset + 8)[0] == 2, 'Archive contains non-iOS platform object: ' + name)
            require(cmd not in (0x24, 0x2f, 0x30), 'Archive contains macOS/tvOS/watchOS object: ' + name)
            offset += size
        count += 1
    require(count > 0, 'Archive has no compiled object members: ' + str(path))
    return count

class Adapter:
    def __init__(self, args):
        self.args = args
        self.root = Path(args.repo).resolve()
        self.work = self.root / 'deps' / '.apelin-native'
        self.source = Path(args.source_root).resolve() if args.source_root else self.root / 'deps' / 'ish'
        self.sdk = Path(args.sdkroot or os.environ.get('SDKROOT', '/__SDKROOT_REQUIRED__')).resolve()
        self.cc = command(os.environ.get('CC'), 'clang')
        self.ar = command(os.environ.get('AR'), 'ar')
        self.ranlib = command(os.environ.get('RANLIB'), 'ranlib')
        self.vcc = command(os.environ.get('VDSO_CC'), 'clang')
        self.vld = command(os.environ.get('VDSO_LD'), 'ld.lld')
        self.flags = ['-target', 'arm64-apple-ios' + args.min_ios, '-isysroot', str(self.sdk), '-fPIC']
        self.jobs = str(args.jobs)

    def check_tools(self, tools):
        for tool in tools:
            require(shutil.which(tool[0]) is not None, 'Missing tool: ' + tool[0])

    def safe_output(self, path):
        path = Path(path)
        require(path.is_relative_to(self.root), 'Output is outside repository: ' + str(path))
        for item in [path] + list(path.parents):
            if item == self.root:
                break
            require(not item.is_symlink(), 'Refusing symlink output path: ' + str(item))

    def native_preflight(self):
        require(sys.platform == 'darwin' and platform.machine().lower() in ('arm64', 'aarch64'),
                '--build requires native Darwin arm64 Python/toolchain; Linux iSH guest is not the native host. --plan is portable.')
        require((self.sdk / 'usr/include').is_dir() and (self.sdk / 'System/Library/Frameworks').is_dir(), 'Set SDKROOT to a complete iPhoneOS device SDK')
        require(not (self.sdk / 'SDKSettings.json').is_file() or 'iphonesimulator' not in (self.sdk / 'SDKSettings.json').read_text().lower(), 'Simulator SDK is not supported')
        self.check_tools([self.cc, self.ar, self.ranlib])
        for output in (self.work / 'probe', self.work / 'last-success.json', self.root / 'deps/libs', self.root / 'deps/include', self.root / 'deps/resources', self.root / 'deps/lame-build'):
            self.safe_output(output)
        self.work.mkdir(parents=True, exist_ok=True)
        probe = self.work / 'probe'; probe.mkdir(exist_ok=True)
        self.safe_output(probe / 'probe.c'); self.safe_output(probe / 'probe')
        (probe / 'probe.c').write_text('#include <TargetConditionals.h>\n#if !TARGET_OS_IPHONE || TARGET_OS_SIMULATOR\n#error iPhoneOS SDK required\n#endif\nint main(void){return 0;}\n')
        run(self.cc + self.flags + [str(probe / 'probe.c'), '-o', str(probe / 'probe')])
        run([str(probe / 'probe')])

    def provenance(self):
        require((self.source / 'meson.build').is_file(), 'Missing iSH source tree: ' + str(self.source))
        provenance = self.root / 'deps/ish-source.json'
        require(provenance.is_file(), 'Missing deps/ish-source.json provenance')
        record = json.loads(provenance.read_text())
        require(record.get('commit') == ISH_COMMIT and record.get('verifiedFromOriginalGitlink') is True,
                'iSH provenance is not the exact original gitlink ' + ISH_COMMIT)
        require('native_offload_set_abort_handler' in (self.source / 'kernel/native_offload.h').read_text(), 'Wrong iSH native-offload API')

    def plan(self):
        return {'mode': 'plan', 'buildPerformed': False, 'buildSucceeded': False,
                'stages': self.args.stages, 'nativeHostRequired': 'Darwin arm64 (not emulated Alpine)',
                'sourceRoot': str(self.source), 'sdkroot': str(self.sdk), 'outputRoot': str(self.root / 'deps'),
                'commands': {
                    'vdsoCompile': self.vcc + ['-target', 'aarch64-linux-gnu', '-ffreestanding', '-fPIC', '-c', '<vdso.c / vdso.S>'],
                    'vdsoLink': self.vld + ['-m', 'aarch64elf', '-shared', '--hash-style=sysv', '-T', '<vdso.lds>', '<objects>', '-o', '<libvdso.so.elf>'],
                    'ish': ['meson setup <new-build> <staged-source> --cross-file <generated> -Ddefault_library=static -Dkernel=ish -Dengine=asbestos -Dguest_arch=arm64 -Djit=true -Djit_emit=false', 'ninja -C <build> -j ' + self.jobs + ' libish.a libish_emu.a libfakefs.a'],
                    'aot': self.cc + self.flags + ['-c', '<actual aot_none.c>', '-o', '<aot_none.o>'],
                    'lame': ['sh <staged-lame/configure> --host=aarch64-apple-darwin --disable-shared --enable-static --disable-frontend --disable-decoder --disable-gtktest --with-pic', 'make -j ' + self.jobs, 'make install'],
                    'rootfs': ['<built-native-fakefsify> <SHA256-verified-aarch64-minirootfs.tar.gz> <new-alpine-rootfs>', 'validate SQLite/fakefs and zip alpine-rootfs/{data,meta.db}'],
                    'ffmpeg': ['BLOCKED: not implemented in this adapter; patched fftools/framework port remains required']},
                'unsupportedStages': ['ffmpeg'], 'warnings': ['Plan does not verify tools or produce build artifacts.', 'Actual iOS execution is unverified until run on target device.', 'No source or SDK is downloaded.']}

    def vdso(self, dest):
        self.check_tools([self.vcc, self.vld])
        directory = dest / 'native-vdso'; directory.mkdir()
        src = self.source / 'vdso/arm64'
        for file in ('vdso.c', 'vdso.S'):
            run(self.vcc + ['-target', 'aarch64-linux-gnu', '-nostdlibinc', '-ffreestanding', '-fPIC'] + shlex.split(os.environ.get('VDSO_CFLAGS', '')) + ['-c', str(src / file), '-o', str(directory / (file + '.o'))])
        output = directory / 'libvdso.so.elf'
        run(self.vld + ['-m', 'aarch64elf', '-shared', '--hash-style=sysv', '-T', str(src / 'vdso.lds')] + shlex.split(os.environ.get('VDSO_LDFLAGS', '')) +
                        [str(directory / 'vdso.c.o'), str(directory / 'vdso.S.o'), '-o', str(output)])
        validate_elf(output)
        return output

    def prepare_ish(self, dest):
        self.provenance()
        staged = dest / 'ish-source'
        shutil.copytree(self.source, staged, symlinks=True,
                        ignore=shutil.ignore_patterns('.git', 'build-*', '__pycache__'))
        vdso = self.vdso(dest)
        # Upstream hardcodes host clang/ld discovery and permits a dummy VDSO.
        # Override ONLY the disposable copy to consume the validated real ELF.
        (staged / 'vdso/arm64/meson.build').write_text(
            "vdso = custom_target('vdso-arm64', input: " + quote_meson(vdso) +
            ", output: 'libvdso.so.elf', command: ['cp', '@INPUT@', '@OUTPUT@'])\n")
        # Upstream staticdefine.sh splits compile_commands on spaces and assumes
        # a fixed number of trailing options. Use argv-aware generation instead.
        helper = staged / 'tools/staticdefine-native.py'
        helper.write_text(STATICDEFINE)
        wrapper = staged / 'tools/staticdefine.sh'
        wrapper.write_text('#!/bin/sh\nexec ' + shlex.quote(sys.executable) + ' ' + shlex.quote(str(helper)) + ' "$@"\n')
        wrapper.chmod(0o755)
        cross = dest / 'ios-native.ini'
        pkg = command(os.environ.get('PKG_CONFIG'), 'pkg-config')
        cross.write_text('[binaries]\nc = ' + meson_array(self.cc + self.flags) +
            '\nar = ' + meson_array(self.ar) + '\nstrip = ' + meson_array(command(os.environ.get('STRIP'), 'strip')) +
            '\npkg-config = ' + meson_array(pkg) +
            "\n[host_machine]\nsystem = 'darwin'\ncpu_family = 'aarch64'\ncpu = 'aarch64'\nendian = 'little'\n" +
            '[built-in options]\nc_link_args = ' + meson_array(self.flags) +
            '\n[properties]\nneeds_exe_wrapper = true\nsys_root = ' + quote_meson(self.sdk) + '\n')
        build = dest / 'ish-build'
        run(['meson', 'setup', str(build), str(staged), '--cross-file', str(cross),
             '--buildtype=release', '-Db_ndebug=true', '-Ddefault_library=static', '-Dlog=',
             '-Dlog_handler=nslog', '-Dkernel=ish', '-Dengine=asbestos', '-Dguest_arch=arm64',
             '-Djit=true', '-Djit_emit=false'])
        return staged, build, vdso

    def ish(self, dest):
        self.check_tools([['meson'], ['ninja'], ['sh'], ['cp']])
        staged, build, vdso = self.prepare_ish(dest)
        run(['ninja', '-C', str(build), '-j', self.jobs, 'libish.a', 'libish_emu.a', 'libfakefs.a'])
        libs = dest / 'publish-libs'; libs.mkdir()
        for name in ('libish.a', 'libish_emu.a', 'libfakefs.a'):
            validate_archive(build / name)
            shutil.copy2(build / name, libs / name)
        stub = dest / 'aot_none.c'; stub.write_text('void ish_aot_none(void) {}\n')
        obj = dest / 'aot_none.o'
        run(self.cc + self.flags + ['-c', str(stub), '-o', str(obj)])
        run(self.ar + ['rcs', str(libs / 'libish_aot.a'), str(obj)])
        run(self.ranlib + [str(libs / 'libish_aot.a')])
        validate_archive(libs / 'libish_aot.a')
        headers = dest / 'publish-include/ish'; headers.mkdir(parents=True)
        for directory in ('emu', 'kernel', 'fs', 'util', 'platform', 'asbestos', 'tools'):
            for source in (staged / directory).rglob('*.h'):
                target = headers / source.relative_to(staged)
                target.parent.mkdir(parents=True, exist_ok=True); shutil.copy2(source, target)
        for name in ('debug.h', 'misc.h', 'xX_main_Xx.h'):
            shutil.copy2(staged / name, headers / name)
        require((build / 'cpu-offsets.h').is_file(), 'Meson did not generate cpu-offsets.h')
        shutil.copy2(build / 'cpu-offsets.h', headers / 'cpu-offsets.h')
        (headers / 'deps').mkdir(); shutil.copy2(staged / 'deps/config.h', headers / 'deps/config.h')
        (headers / 'ish.h').write_text(UMBRELLA)
        resources = dest / 'publish-resources'; resources.mkdir()
        shutil.copy2(vdso, resources / 'libvdso.so.elf')
        require((staged / 'app/RootfsPatch.bundle').is_dir(), 'Missing original RootfsPatch.bundle')
        shutil.copytree(staged / 'app/RootfsPatch.bundle', resources / 'RootfsPatch.bundle', symlinks=True)
        self.publish_tree(libs, self.root / 'deps/libs')
        self.publish_tree(headers.parent, self.root / 'deps/include')
        self.publish_tree(resources, self.root / 'deps/resources')
        return {'archives': ['libish.a', 'libish_emu.a', 'libfakefs.a', 'libish_aot.a'],
                'aot': 'Compiled valid stub; acceleration images intentionally not included',
                'sourceCommit': ISH_COMMIT, 'vdsoSHA256': sha256(vdso)}

    def publish_tree(self, source, destination):
        self.safe_output(destination)
        destination.mkdir(parents=True, exist_ok=True)
        for item in source.iterdir():
            target = destination / item.name
            if item.is_dir():
                if target.exists():
                    require(not target.is_symlink() and target.is_dir(), 'Unsafe output: ' + str(target))
                    shutil.rmtree(target)
                shutil.copytree(item, target, symlinks=True)
            else:
                require(not target.is_symlink(), 'Refusing symlink output: ' + str(target))
                temporary = destination / ('.' + item.name + '.native-tmp')
                require(not temporary.exists() and not temporary.is_symlink(), 'Stale temporary publication: ' + str(temporary))
                shutil.copy2(item, temporary); os.replace(temporary, target)

    def lame(self, dest):
        self.check_tools([['make'], ['sh']])
        source = self.root / 'deps/lame-3.100'
        require((source / 'configure').is_file(), 'Vendored LAME 3.100 configure is missing; no download is performed')
        staged = dest / 'lame-source'
        shutil.copytree(source, staged, symlinks=True, ignore=shutil.ignore_patterns('.git', '*.o', '*.lo', '.libs', '.deps', 'config.status', 'config.log', 'Makefile'))
        prefix = dest / 'lame-install'
        env = os.environ.copy()
        env.update(CC=shlex.join(self.cc), AR=shlex.join(self.ar), RANLIB=shlex.join(self.ranlib),
                   CFLAGS=shlex.join(self.flags + ['-Oz', '-Wno-implicit-function-declaration']), LDFLAGS=shlex.join(self.flags))
        run(['sh', str(staged / 'configure'), '--prefix=' + str(prefix), '--host=aarch64-apple-darwin',
             '--disable-shared', '--enable-static', '--disable-frontend', '--disable-decoder', '--disable-gtktest', '--with-pic'], cwd=staged, env=env)
        run(['make', '-j', self.jobs], cwd=staged, env=env)
        run(['make', 'install'], cwd=staged, env=env)
        count = validate_archive(prefix / 'lib/libmp3lame.a')
        require((prefix / 'include/lame/lame.h').is_file(), 'LAME install did not produce its API header')
        self.publish_tree(prefix, self.root / 'deps/lame-build')
        return {'archive': 'deps/lame-build/lib/libmp3lame.a', 'objectMembers': count}

    def rootfs(self, dest):
        self.check_tools([['meson'], ['ninja'], command(os.environ.get('PKG_CONFIG'), 'pkg-config')])
        require(self.args.minirootfs and self.args.minirootfs_sha256, 'rootfs requires --minirootfs and --minirootfs-sha256 (no download)')
        archive = Path(self.args.minirootfs).resolve()
        require(archive.is_file() and sha256(archive) == self.args.minirootfs_sha256.lower(), 'Alpine minirootfs SHA-256 mismatch or missing archive')
        # Validate input names without extracting it in Python. fakefsify owns
        # conversion, including Linux metadata and guest symlink representation.
        count = 0; has_shell = False; has_arm_loader = False
        with tarfile.open(archive, 'r:*') as tar:
            for entry in tar:
                parts = Path(entry.name).parts
                require(not entry.name.startswith('/') and '..' not in parts and '\x00' not in entry.name, 'Unsafe minirootfs archive pathname')
                count += 1
                require(count <= 200000, 'Unreasonable minirootfs member count')
                name = entry.name.removeprefix('./')
                has_shell |= name == 'bin/sh'
                has_arm_loader |= name == 'lib/ld-musl-aarch64.so.1'
        require(has_shell and has_arm_loader, 'Expected Alpine AArch64 minirootfs bin/sh and musl loader')
        staged, build, _ = self.prepare_ish(dest)
        # Dependency resolution must really find a device libarchive; no fake
        # executable/cache is accepted if tools/fakefsify is absent.
        run(['ninja', '-C', str(build), '-j', self.jobs, 'tools/fakefsify'])
        fakefsify = build / 'tools/fakefsify'
        require(fakefsify.is_file(), 'libarchive development files/pkg-config are required to build fakefsify')
        tree = dest / 'alpine-rootfs'
        run([str(fakefsify), str(archive), str(tree)])
        require((tree / 'data/bin').is_dir() and (tree / 'meta.db').is_file(), 'fakefsify produced no valid fakefs root')
        with sqlite3.connect(str(tree / 'meta.db')) as db:
            require(db.execute('PRAGMA integrity_check').fetchone() == ('ok',), 'fakefs meta.db integrity failed')
            db.execute('PRAGMA wal_checkpoint(TRUNCATE)')
        output = dest / 'alpine-rootfs.zip'
        with zipfile.ZipFile(output, 'w', zipfile.ZIP_DEFLATED, allowZip64=True) as zipped:
            for directory, directories, files in os.walk(tree, followlinks=False):
                for name in directories + files:
                    path = Path(directory) / name
                    require(not path.is_symlink(), 'Unexpected native symlink in fakefs backing tree')
                    if name.endswith(('.db-wal', '.db-shm')):
                        continue
                    zipped.write(path, str(path.relative_to(dest)))
        with zipfile.ZipFile(output) as zipped:
            require('alpine-rootfs/meta.db' in zipped.namelist() and zipped.testzip() is None, 'Invalid rootfs ZIP')
        publication = dest / 'rootfs-publication'; publication.mkdir()
        shutil.copy2(output, publication / output.name)
        self.publish_tree(publication, self.root / 'deps/resources')
        return {'archive': 'deps/resources/alpine-rootfs.zip', 'sha256': sha256(output),
                'sourceSHA256': self.args.minirootfs_sha256.lower(), 'members': count,
                'overlay': 'Unmodified Alpine fakefs; Minis RootfsPatch.bundle is exported by ish stage; no native metadata-bypassing rootfs edits'}

STATICDEFINE = r'''#!/usr/bin/env python3
import ast,json,pathlib,re,shlex,subprocess,sys
commands,source,output,dep=sys.argv[1:]
entries=json.loads(pathlib.Path(commands).read_text())
entry=next((x for x in entries if x['file'].endswith('asbestos/asbestos.c')),None)
if entry is None:
    entry=next(x for x in entries if x['file'].endswith('.c'))
args=entry.get('arguments') or shlex.split(entry['command'])
flags=[];i=0
while i<len(args):
    arg=args[i]
    if arg in ('-o','-MF','-MT','-MQ'):
        i+=2;continue
    if arg in ('-c','-MD','-MMD','-MP'):
        i+=1;continue
    if arg==entry['file'] or arg.endswith(('/asbestos/asbestos.c',)):
        i+=1;continue
    # compile_commands may spell its input relative to the build directory.
    if not arg.startswith('-') and pathlib.Path(entry['directory'],arg).resolve()==pathlib.Path(entry['file']).resolve():
        i+=1;continue
    flags.append(arg);i+=1
header=str(pathlib.Path(__file__).with_name('staticdefine.h'))
result=subprocess.run(flags+[source,'-include',header,'-MD','-MQ',output,'-MF',dep,'-S','-o','-'],cwd=entry['directory'],check=True,capture_output=True,text=True)
lines=[]
for line in result.stdout.splitlines():
    match=re.match(r'\s*\.ascii\s+("(?:\\.|[^"\\])*")',line)
    if not match: continue
    text=ast.literal_eval(match[1])
    for text in text.splitlines():
        if text.startswith('->#'): lines.append('/* '+text[3:]+' */')
        elif text.startswith('->'):
            values=text[2:].split(None,2)
            if len(values)>=2:
                lines.append('#define '+values[0]+' '+values[1].lstrip('$#')+(' /* '+values[2]+' */' if len(values)>2 else ''))
if not any(x.startswith('#define ') for x in lines): raise SystemExit('No cpu offsets emitted; refusing empty header')
pathlib.Path(output).write_text('\n'.join(lines)+'\n')
'''

UMBRELLA = '''/* Generated for the exact original Minis iSH fork. */
#ifndef ISH_H
#define ISH_H
#include "misc.h"
#include "debug.h"
#include "util/verbosetrace.h"
#include "kernel/init.h"
#include "kernel/task.h"
#include "kernel/calls.h"
#include "kernel/fs.h"
#include "kernel/memory.h"
#include "kernel/signal.h"
#include "kernel/errno.h"
#include "fs/fd.h"
#include "fs/stat.h"
#include "fs/tty.h"
#include "fs/fake.h"
#include "fs/real.h"
#include "fs/poll.h"
#include "fs/dev.h"
#include "emu/cpu.h"
#include "emu/tlb.h"
#include "emu/mmu.h"
#include "platform/platform.h"
#endif
'''

def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--plan', action='store_true', help='Read-only command plan; does not validate or build')
    mode.add_argument('--build', action='store_true', help='Execute selected implemented stages on native Darwin arm64')
    parser.add_argument('--repo', default=str(Path(__file__).resolve().parent.parent))
    parser.add_argument('--stage', dest='stages', action='append', choices=STAGES, help='Repeat in dependency order. Default: ish. FFmpeg is explicitly unsupported.')
    parser.add_argument('--source-root', help='Exact iSH source directory; default deps/ish (provenance still required)')
    parser.add_argument('--sdkroot', help='iPhoneOS SDK; defaults to SDKROOT environment variable')
    parser.add_argument('--min-ios', default='16.0')
    parser.add_argument('--jobs', type=int, default=2)
    parser.add_argument('--minirootfs', help='Local Alpine AArch64 minirootfs archive; no automatic download')
    parser.add_argument('--minirootfs-sha256', help='Pinned, independently obtained SHA-256 for minirootfs')
    args = parser.parse_args(argv)
    args.stages = args.stages or ['ish']
    try:
        require(bool(re.fullmatch(r'\d+\.\d+(?:\.\d+)?', args.min_ios)), 'Invalid --min-ios')
        require(1 <= args.jobs <= 16, '--jobs must be between 1 and 16; default 2 for device memory')
        require(len(set(args.stages)) == len(args.stages), 'Duplicate stages are not allowed')
        if args.minirootfs_sha256:
            require(bool(re.fullmatch(r'[0-9a-fA-F]{64}', args.minirootfs_sha256)), 'SHA-256 must be exactly 64 hexadecimal digits')
        adapter = Adapter(args)
        require((adapter.root / 'deps').is_dir(), '--repo must identify the Minis source repository')
        if args.plan:
            print(json.dumps(adapter.plan(), indent=2))
            return 0
        require('ffmpeg' not in args.stages,
                'FFmpeg stage is not implemented: needs verified 6.1.2 source, patched fftools/thread-local stdio and all framework install-name exports. No build was started.')
        adapter.native_preflight()
        results = {}
        for stage in args.stages:
            if stage in ('ish', 'rootfs'):
                adapter.provenance()
            with tempfile.TemporaryDirectory(prefix=stage + '-', dir=str(adapter.work)) as temporary:
                results[stage] = getattr(adapter, stage)(Path(temporary))
        receipt = {'mode': 'build', 'buildSucceeded': True, 'selectedStagesOnly': True,
                   'stages': results, 'platform': 'iPhoneOS arm64',
                   'doesNotBuild': ['FFmpeg', 'rclone', 'Swift packages', 'Minis application', 'deb package'],
                   'warning': 'Completion applies only to the selected dependency stages, not the full app.'}
        print(json.dumps(receipt, indent=2))
        (adapter.work / 'last-success.json').write_text(json.dumps(receipt, indent=2) + '\n')
        return 0
    except (Blocked, ValueError, OSError, tarfile.TarError, sqlite3.Error, zipfile.BadZipFile) as error:
        print(json.dumps({'mode': 'build' if args.build else 'plan', 'buildSucceeded': False,
                          'error': str(error), 'note': 'No full Minis build success is claimed. Earlier completed stages, if any, may remain published.'}), file=sys.stderr)
        return 2

if __name__ == '__main__':
    raise SystemExit(main())
