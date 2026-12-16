#!/usr/bin/env python3
"""Portable adapter tests; optional real ELF test does not claim iOS builds."""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / 'deps/apelin-native.py'
spec = importlib.util.spec_from_file_location('native_adapter', SCRIPT)
native = importlib.util.module_from_spec(spec)
spec.loader.exec_module(native)

def ar_member(name, data):
    header = (name + '/').ljust(16) + '0'.ljust(12) + '0'.ljust(6) + '0'.ljust(6) + '100644'.ljust(8) + str(len(data)).ljust(10) + '`\n'
    return header.encode() + data + (b'\n' if len(data) & 1 else b'')

class AdapterTests(unittest.TestCase):
    def invoke(self, *args):
        return subprocess.run([sys.executable, str(SCRIPT), *args], capture_output=True, text=True)

    def test_plan_is_readonly_and_explicitly_not_built(self):
        with tempfile.TemporaryDirectory(prefix='native test ') as directory:
            root = Path(directory); (root / 'deps').mkdir()
            result = self.invoke('--repo', directory, '--plan', '--stage', 'ish', '--stage', 'ffmpeg')
            self.assertEqual(result.returncode, 0, result.stderr)
            report = json.loads(result.stdout)
            self.assertFalse(report['buildPerformed'])
            self.assertFalse(report['buildSucceeded'])
            self.assertEqual(report['unsupportedStages'], ['ffmpeg'])
            self.assertEqual(list((root / 'deps').iterdir()), [])
            self.assertIn('ld.lld', report['commands']['vdsoLink'][0])

    def test_invalid_jobs_and_digest_fail(self):
        for args in [('--jobs', '0'), ('--jobs', '17'), ('--minirootfs-sha256', 'not-a-hash'), ('--min-ios', '16;false')]:
            result = self.invoke('--plan', *args)
            self.assertEqual(result.returncode, 2)
            self.assertFalse(json.loads(result.stderr)['buildSucceeded'])

    def test_unimplemented_ffmpeg_never_starts_a_build(self):
        result = self.invoke('--build', '--stage', 'ish', '--stage', 'ffmpeg')
        self.assertEqual(result.returncode, 2)
        self.assertIn('No build was started', result.stderr)
        self.assertEqual(result.stdout, '')

    @unittest.skipIf(sys.platform == 'darwin', 'Linux-host rejection test')
    def test_non_native_host_refused_before_creating_work(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory); (root / 'deps').mkdir()
            result = self.invoke('--repo', directory, '--build')
            self.assertEqual(result.returncode, 2)
            self.assertIn('native Darwin arm64', result.stderr)
            self.assertEqual(list((root / 'deps').iterdir()), [])

    def test_elf_validation_rejects_macho_wrong_machine_and_oversize(self):
        with tempfile.TemporaryDirectory() as directory:
            p = Path(directory) / 'vdso'
            data = bytearray(64); data[:6] = b'\x7fELF\x02\x01'; struct.pack_into('<HH', data, 16, 3, 183)
            p.write_bytes(data); native.validate_elf(p)
            for content in (b'\xcf\xfa\xed\xfe' + bytes(60), data + bytes(8192), data[:18] + b'\x3e\x00' + data[20:]):
                p.write_bytes(content)
                with self.assertRaises(native.Blocked): native.validate_elf(p)

    def test_archive_requires_real_arm64_ios_objects(self):
        with tempfile.TemporaryDirectory() as directory:
            p = Path(directory) / 'lib.a'
            p.write_bytes(b'!<arch>\n')
            with self.assertRaises(native.Blocked): native.validate_archive(p)
            macho = struct.pack('<IIIIIIII', 0xfeedfacf, 0x100000c, 0, 1, 1, 24, 0, 0) + struct.pack('<IIIIII', 0x32, 24, 2, 0x100000, 0x100000, 0)
            p.write_bytes(b'!<arch>\n' + ar_member('actual.o', macho))
            self.assertEqual(native.validate_archive(p), 1)
            simulator = bytearray(macho); struct.pack_into('<I', simulator, 40, 7)
            p.write_bytes(b'!<arch>\n' + ar_member('sim.o', simulator))
            with self.assertRaises(native.Blocked): native.validate_archive(p)
            p.write_bytes(b'!<arch>\n' + ar_member('linux.o', b'\x7fELF' + bytes(64)))
            with self.assertRaises(native.Blocked): native.validate_archive(p)

    def test_static_offsets_helper_handles_spaces(self):
        with tempfile.TemporaryDirectory(prefix='offset source ') as directory:
            root = Path(directory); (root / 'asbestos').mkdir()
            (root / 'asbestos/asbestos.c').write_text('')
            (root / 'staticdefine.h').write_text('')
            (root / 'offsets.c').write_text('')
            compiler = root / 'fake compiler.py'
            compiler.write_text('print(\'  .ascii "->OFFSET $16 offset description"\')\n')
            helper = root / 'helper.py'; helper.write_text(native.STATICDEFINE)
            commands = root / 'compile_commands.json'
            commands.write_text(json.dumps([{'file': str(root / 'asbestos/asbestos.c'), 'directory': directory,
                'arguments': [sys.executable, str(compiler), '-MD', '-MF', 'old.d', '-o', 'old.o', '-c', str(root / 'asbestos/asbestos.c')]}]))
            result = subprocess.run([sys.executable, str(helper), str(commands), str(root / 'offsets.c'), str(root / 'cpu-offsets.h'), str(root / 'cpu-offsets.h.d')], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('#define OFFSET 16', (root / 'cpu-offsets.h').read_text())

    def test_output_symlink_escape_is_rejected(self):
        class Args:
            repo = str(ROOT); source_root = None; sdkroot = None; min_ios = '16.0'; jobs = 1
        with tempfile.TemporaryDirectory() as directory:
            adapter = native.Adapter(Args()); adapter.root = Path(directory)
            (adapter.root / 'deps').mkdir()
            (adapter.root / 'deps/libs').symlink_to('/tmp', target_is_directory=True)
            with self.assertRaises(native.Blocked): adapter.safe_output(adapter.root / 'deps/libs/file.a')
            with self.assertRaises(native.Blocked): adapter.safe_output(Path('/tmp/outside.a'))

    @unittest.skipUnless(shutil.which('clang') and shutil.which('llvm-ar'), 'Mach-O backend unavailable')
    def test_actual_ios_arm64_stub_archive(self):
        with tempfile.TemporaryDirectory(prefix='macho archive ') as directory:
            root = Path(directory); (root / 'stub.c').write_text('void ish_aot_none(void) {}\n')
            subprocess.run(['clang', '-target', 'arm64-apple-ios16.0', '-c', str(root / 'stub.c'), '-o', str(root / 'stub.o')], check=True)
            subprocess.run(['llvm-ar', 'rcs', str(root / 'libish_aot.a'), str(root / 'stub.o')], check=True)
            self.assertEqual(native.validate_archive(root / 'libish_aot.a'), 1)

    @unittest.skipUnless(shutil.which('clang') and shutil.which('ld.lld'), 'ELF toolchain unavailable')
    def test_actual_aarch64_vdso_build(self):
        class Args:
            repo = str(ROOT); source_root = None; sdkroot = None; min_ios = '16.0'; jobs = 1
        with tempfile.TemporaryDirectory(prefix='vdso native ') as directory:
            output = native.Adapter(Args()).vdso(Path(directory))
            native.validate_elf(output)
            self.assertLessEqual(output.stat().st_size, 8192)

if __name__ == '__main__':
    unittest.main(verbosity=2)
