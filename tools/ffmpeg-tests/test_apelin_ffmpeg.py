#!/usr/bin/env python3
"""Portable tests for command contracts, archive verification and Mach-O checks."""
import hashlib
import importlib.util
import io
import json
import re
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tarfile
import tempfile
import unittest

ROOT=Path(__file__).resolve().parents[2]
SCRIPT=ROOT/'deps/apelin-ffmpeg.py'
spec=importlib.util.spec_from_file_location('ffmpeg_adapter',SCRIPT);mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod)

class Args:
    repo=str(ROOT);sdkroot='/a device SDK';lame_prefix=None;min_ios='16.0';jobs=2
    source=None;sha256=None

class Tests(unittest.TestCase):
    def call(self,*args):return subprocess.run([sys.executable,str(SCRIPT),*args],capture_output=True,text=True)

    def test_plan_does_not_claim_compilation(self):
        result=self.call('--plan');self.assertEqual(result.returncode,0,result.stderr)
        plan=json.loads(result.stdout);self.assertFalse(plan['buildPerformed']);self.assertFalse(plan['buildSucceeded'])
        self.assertEqual(len(plan['frameworks']),7)
        self.assertTrue(plan['unsigned']);self.assertIn('ffmpeg_reset_statics',plan['requiredExports'])

    def test_configure_is_lgpl_and_uses_separate_fftools(self):
        flags=mod.Builder(Args()).configure(Path('/source'),Path('/install'))
        for expected in ('--disable-gpl','--disable-nonfree','--disable-programs','--enable-libmp3lame','--disable-metal','--disable-autodetect','--enable-securetransport'):
            self.assertIn(expected,flags)
        self.assertFalse(any('xcrun' in x or 'xcodebuild' in x for x in flags))
        self.assertIn('ffmpeg',mod.TOOLS);self.assertNotIn('ffprobe',mod.TOOLS)
        self.assertTrue(any('-target arm64-apple-ios16.0' in x for x in flags))

    def archive(self,path,names=None):
        files={'ffmpeg-6.1.2/RELEASE':b'6.1.2\n','ffmpeg-6.1.2/configure':b'#!/bin/sh\n','ffmpeg-6.1.2/fftools/ffmpeg.c':b'int main(int argc, char **argv){}\n'}
        files.update(names or {})
        with tarfile.open(path,'w') as tar:
            for name,data in files.items():
                item=tarfile.TarInfo(name);item.size=len(data);item.mode=0o644;tar.addfile(item,io.BytesIO(data))

    def test_validated_source_extraction_and_wrong_hash(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory);archive=root/'source.tar';self.archive(archive)
            hash=mod.digest(archive)
            result=mod.extract_verified(archive,hash,root/'out');self.assertEqual(result.name,'ffmpeg-6.1.2')
            with self.assertRaises(mod.Blocked):mod.extract_verified(archive,'0'*64,root/'bad')
            self.assertFalse((root/'bad').exists())

    def test_archive_traversal_and_links_refused(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory);archive=root/'source.tar';self.archive(archive,{'ffmpeg-6.1.2/../../escape':b'x'})
            with self.assertRaises(mod.Blocked):mod.extract_verified(archive,mod.digest(archive),root/'bad')
            with tarfile.open(archive,'w') as tar:
                item=tarfile.TarInfo('ffmpeg-6.1.2/link');item.type=tarfile.SYMTYPE;item.linkname='/etc/passwd';tar.addfile(item)
            with self.assertRaises(mod.Blocked):mod.extract_verified(archive,mod.digest(archive),root/'link')

    def test_pinned_local_patch_inputs_match(self):
        for name,hash in mod.PATCHES.items():self.assertEqual(mod.digest(ROOT/'deps/ffmpeg-patch'/name),hash)

    def macho(self,platform=2,identity='@rpath/libavcodec.framework/libavcodec'):
        name=identity.encode()+b'\0';size=(24+len(name)+7)//8*8
        command=struct.pack('<IIIIII',0xd,size,24,0,0,0)+name+bytes(size-24-len(name))
        build=struct.pack('<IIIIII',0x32,24,platform,0x100000,0x100000,0)
        return struct.pack('<IIIIIIII',0xfeedfacf,0x100000c,0,6,2,len(command)+len(build),0,0)+command+build

    def test_framework_platform_identity_parser(self):
        with tempfile.TemporaryDirectory() as directory:
            p=Path(directory)/'binary';p.write_bytes(self.macho());identity,loads=mod.read_macho(p)
            self.assertEqual(identity,'@rpath/libavcodec.framework/libavcodec');self.assertEqual(loads,[])
            for data in (self.macho(platform=7),b'\x7fELF'+bytes(80),self.macho()[:-1]):
                p.write_bytes(data)
                with self.assertRaises(mod.Blocked):mod.read_macho(p)

    @unittest.skipIf(sys.platform=='darwin','wrong-host test')
    def test_build_refuses_linux_no_fake_success(self):
        result=self.call('--build');self.assertEqual(result.returncode,2)
        self.assertFalse(json.loads(result.stderr)['buildSucceeded']);self.assertIn('native Darwin arm64',result.stderr)

    def test_invalid_arguments_fail_closed(self):
        for args in (('--jobs','0'),('--min-ios','16;true')):
            result=self.call('--plan',*args);self.assertEqual(result.returncode,2)
            self.assertFalse(json.loads(result.stderr)['buildSucceeded'])

    def test_output_scope_refuses_symlink(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory);(root/'escape').symlink_to('/tmp',target_is_directory=True)
            with self.assertRaises(mod.Blocked):mod.safe_destination(root/'escape/file',root)
            with self.assertRaises(mod.Blocked):mod.safe_destination(Path('/outside'),root)

    @unittest.skipUnless(shutil.which('clang') and shutil.which('ld64.lld'),'Mach-O linker unavailable')
    def test_real_ios_macho_dylib_without_sdk_dependencies(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory);(root/'x.c').write_text('int ffmpeg_test_export(void){return 1;}\n')
            subprocess.run(['clang','-target','arm64-apple-ios16.0','-c',str(root/'x.c'),'-o',str(root/'x.o')],check=True)
            subprocess.run(['ld64.lld','-dylib','-arch','arm64','-platform_version','ios','16.0','16.0','-install_name','@rpath/test.framework/test','-o',str(root/'test'),str(root/'x.o')],check=True)
            identity,_=mod.read_macho(root/'test');self.assertEqual(identity,'@rpath/test.framework/test')

if __name__=='__main__':unittest.main(verbosity=2)
