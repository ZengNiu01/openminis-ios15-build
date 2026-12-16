"""Synthetic load commands plus a real SDK-free clang/lld arm64-iOS fixture."""
from pathlib import Path
import importlib.util
import shutil
import struct
import subprocess
import tempfile
import unittest

TOOLS = Path(__file__).resolve().parents[1]
def load(name):
    s = importlib.util.spec_from_file_location(name.replace('-', '_'), TOOLS / (name + '.py'))
    m = importlib.util.module_from_spec(s); s.loader.exec_module(m); return m
D = load('devkit-dyld')
B = load('devkit-build')

def text_command(cmd, text, base):
    raw = text.encode() + b'\0'
    size = (base + len(raw) + 7) & ~7
    return struct.pack('<III', cmd, size, base) + bytes(base - 12) + raw + bytes(size - base - len(raw))

def image(path, loads=(), rpaths=(), kind=2, platform=2, minimum=0x100000):
    commands = [struct.pack('<6I', 0x32, 24, platform, minimum, 0x110200, 0)]
    commands += [text_command(0x8000001c, p, 12) for p in rpaths]
    commands += [text_command(cmd, p, 24) for cmd, p in loads]
    if kind == 6:
        commands.append(text_command(0xd, '@rpath/' + path.name, 24))
    body = b''.join(commands)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(struct.pack('<8I', 0xfeedfacf, 0x100000c, 0, kind, len(commands), len(body), 0, 0) + body)
    return path

class DyldTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='mdy-'); self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.daemon = self.root / 'usr/libexec/zengniu-minis-devkitd'
        self.lib = self.root / 'usr/libexec/zengniu-minis-devkit/libDep.dylib'

    def test_old_daemon_rpath_does_not_find_worker_libraries(self):
        image(self.daemon, [(0xc, '@rpath/libDep.dylib')], ['@executable_path'])
        image(self.lib, kind=6)
        with self.assertRaisesRegex(D.DyldError, 'unresolved strong'):
            D.audit_payload(self.root)

    def test_new_daemon_rpath_resolves_library(self):
        image(self.daemon, [(0xc, '@rpath/libDep.dylib')], ['@executable_path', '@executable_path/zengniu-minis-devkit'])
        image(self.lib, kind=6)
        result = D.audit_payload(self.root)
        self.assertEqual(result['checkedImages'], 2)
        self.assertEqual(result['imports'][0]['resolution'], 'usr/libexec/zengniu-minis-devkit/libDep.dylib')
        self.assertFalse(result['deviceDyldExecuted'])
        self.assertFalse(result['systemSymbolAvailabilityVerified'])

    def test_transitive_loader_path_and_inherited_executable_context(self):
        image(self.daemon, [(0xc, '@rpath/libDep.dylib')], ['@executable_path/zengniu-minis-devkit'])
        image(self.lib, [(0xc, '@loader_path/libSub.dylib')], kind=6)
        image(self.lib.with_name('libSub.dylib'), [(0xc, '@rpath/libDep.dylib')], kind=6)
        result = D.audit_payload(self.root)
        self.assertEqual(result['checkedImages'], 3)
        self.assertEqual(len(result['imports']), 3)

    def test_extension_executable_has_its_own_runpaths(self):
        app = self.root / 'Applications/Minis.app'
        ext = app / 'PlugIns/Test.appex/Test'
        image(app / 'Minis')
        image(ext, [(0xc, '@rpath/Dep.framework/Dep')], ['@executable_path/../../Frameworks'])
        image(app / 'Frameworks/Dep.framework/Dep', kind=6)
        self.assertEqual(D.audit_payload(self.root)['entryExecutables'], 2)

    def test_optional_weak_missing_and_system_import_are_distinguished(self):
        image(self.daemon, [(0x80000018, '@rpath/Optional.dylib'), (0xc, '/usr/lib/libSystem.B.dylib')])
        rows = D.audit_payload(self.root)['imports']
        self.assertEqual(rows[0]['resolution'], 'optional-weak-absent')
        self.assertEqual(rows[1]['resolution'], 'system-assumption-not-symbol-validation')

    def test_compatibility_library_is_not_assumed_to_be_in_old_os(self):
        image(self.daemon, [(0xc, '/usr/lib/swift/libswiftCompatibilitySpan.dylib')])
        with self.assertRaisesRegex(D.DyldError, 'unresolved strong'):
            D.audit_payload(self.root)

    def test_wrong_platform_minimum_cpu_and_filetype(self):
        for kwargs in ({'platform': 7}, {'minimum': 0x100200}, {'kind': 1}):
            with self.subTest(kwargs=kwargs):
                image(self.daemon, **kwargs)
                with self.assertRaises(D.DyldError): D.audit_payload(self.root)
        image(self.daemon)
        data = bytearray(self.daemon.read_bytes()); struct.pack_into('<I', data, 4, 0x1000007)
        self.daemon.write_bytes(data)
        with self.assertRaises(D.DyldError): D.audit_payload(self.root)

    def test_malformed_headers_and_string_offsets(self):
        for variant in ('truncated', 'size', 'offset', 'terminator', 'count'):
            with self.subTest(variant=variant):
                image(self.daemon, [(0xc, '@rpath/libDep.dylib')])
                data = bytearray(self.daemon.read_bytes())
                if variant == 'truncated': data = data[:-1]
                elif variant == 'size': struct.pack_into('<I', data, 60, 7)
                elif variant == 'offset': struct.pack_into('<I', data, 64, 0)
                elif variant == 'terminator': data[80:] = b'X' * (len(data) - 80)
                else: struct.pack_into('<I', data, 16, 1)
                self.daemon.write_bytes(data)
                with self.assertRaises(D.DyldError): D.audit_payload(self.root)

    def test_arbitrary_text_file_cannot_satisfy_dependency(self):
        image(self.daemon, [(0xc, '@rpath/libDep.dylib')], ['@executable_path/zengniu-minis-devkit'])
        self.lib.parent.mkdir(parents=True); self.lib.write_text('not a dylib')
        with self.assertRaisesRegex(D.DyldError, 'non-dylib'):
            D.audit_payload(self.root)

    def test_escape_and_rootless_residue_in_roothide_are_rejected(self):
        for rpath in ('@executable_path/../../../../..', '/var/jb/usr/lib'):
            image(self.daemon, rpaths=[rpath])
            with self.subTest(rpath=rpath), self.assertRaises(D.DyldError):
                D.audit_payload(self.root)

    def test_rootless_absolute_path_in_rootless_payload(self):
        main = self.root / 'var/jb/usr/libexec/tool'
        lib = self.root / 'var/jb/usr/lib/libDep.dylib'
        image(main, [(0xc, '/var/jb/usr/lib/libDep.dylib')]); image(lib, kind=6)
        self.assertTrue(D.audit_payload(self.root, '/var/jb')['packagedPathClosureVerified'])

    def test_symlink_and_empty_payload_are_rejected(self):
        with self.assertRaisesRegex(D.DyldError, 'No Mach-O'):
            D.audit_payload(self.root)
        image(self.daemon)
        (self.root / 'link').symlink_to(self.daemon)
        with self.assertRaisesRegex(D.DyldError, 'Symlink'):
            D.audit_payload(self.root)

    def test_real_builder_uses_extra_rpath_only_for_daemon(self):
        selected = [{'target': n, 'destination': p, 'sources': ['main.swift']} for n, p in B.TARGETS.items()]
        rows = B.commands(selected, Path('/vendor'), Path('/swiftc'), Path('/sdk'), Path('/resources'), self.root / 'out', 'Release', 'arm64-apple-ios16.0')
        self.assertIn('@executable_path/zengniu-minis-devkit', rows[0]['argv'])
        for item in rows[1:]: self.assertNotIn('@executable_path/zengniu-minis-devkit', item['argv'])

    @unittest.skipUnless(shutil.which('clang') and shutil.which('ld64.lld'), 'Mach-O toolchain unavailable')
    def test_real_sdk_free_ios_dylib_and_daemon_link_path(self):
        source = self.root / 'fixture.c'; obj = self.root / 'fixture.o'
        source.write_text('int entry(void) { return 7; }\n')
        subprocess.run(['clang', '-target', 'arm64-apple-ios16.0', '-c', str(source), '-o', str(obj)], check=True)
        self.lib.parent.mkdir(parents=True)
        common = ['ld64.lld', '-arch', 'arm64', '-platform_version', 'ios', '16.0', '17.2', '-no_adhoc_codesign']
        subprocess.run(common + ['-dylib', '-install_name', '@rpath/libDep.dylib', '-o', str(self.lib), str(obj)], check=True)
        self.daemon.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(common + ['-e', '_entry', '-rpath', '@executable_path/zengniu-minis-devkit', '-needed_library', str(self.lib), '-o', str(self.daemon), str(obj)], check=True)
        # Object files are build intermediates, never part of the staged payload.
        obj.unlink()
        report = D.audit_payload(self.root)
        self.assertEqual(report['checkedImages'], 2)
        self.assertEqual(report['imports'][0]['resolution'], 'usr/libexec/zengniu-minis-devkit/libDep.dylib')

if __name__ == '__main__': unittest.main()
