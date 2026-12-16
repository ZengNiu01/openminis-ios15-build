"""Actual LLVM lipo fixture tests; no Xcode/Apple compilation or signing claim."""
import importlib.util
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]

def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

thin = load('cloud_thin_fixture', ROOT / 'scripts/cloud-thin.py')
fixtures = load('macho_fixture', ROOT / 'tools/cloud-package-tests/test_cloud_package.py')
LIPO = shutil.which('lipo') or shutil.which('llvm-lipo')


def universal(path, magic=b'\xca\xfe\xba\xbe', cpus=(0x100000c, 0x1000007), kind=2):
    blobs = []
    for i, cpu in enumerate(cpus):
        temp = path.parent / ('slice' + str(i))
        fixtures.macho(temp, kind)
        data = bytearray(temp.read_bytes())
        struct.pack_into('<I', data, 4, cpu)
        blobs.append(bytes(data))
        temp.unlink()
    endian = '>' if magic in (b'\xca\xfe\xba\xbe', b'\xca\xfe\xba\xbf') else '<'
    wide = magic in (b'\xca\xfe\xba\xbf', b'\xbf\xba\xfe\xca')
    result = bytearray(magic + struct.pack(endian + 'I', len(cpus)))
    for i, (cpu, blob) in enumerate(zip(cpus, blobs)):
        values = (cpu, 0, (i + 1) * 4096, len(blob), 12)
        result += struct.pack(endian + ('IIQQII' if wide else 'IIIII'), *(values + (0,) if wide else values))
    for i, blob in enumerate(blobs):
        offset = (i + 1) * 4096
        result.extend(bytes(offset - len(result)))
        result.extend(blob)
    path.write_bytes(result)
    path.chmod(0o755)


@unittest.skipUnless(LIPO, 'requires real lipo or llvm-lipo (not a mocked thinner)')
class ThinTests(unittest.TestCase):
    def setUp(self):
        # These architecture fixtures deliberately model iOS16 load commands.
        gate = patch.object(fixtures.pkg, 'MINIMUM_IOS', '16.0')
        gate.start(); self.addCleanup(gate.stop)
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_actual_app_engine_and_nested_framework_bytes_are_thinned(self):
        app, engine = self.root / 'app-products', self.root / 'engine-products'
        paths = [app / 'ZengniuMinis.app/ZengniuMinis',
                 app / 'ZengniuMinis.app/Frameworks/libarchive.framework/libarchive',
                 app / 'ZengniuMinis.app/PlugIns/MinisShare.appex/MinisShare',
                 engine / 'libswiftCompatibilitySpan.dylib', engine / 'apelind']
        for path in paths:
            path.parent.mkdir(parents=True, exist_ok=True)
            universal(path, kind=6 if path.suffix == '.dylib' or path.name == 'libarchive' else 2)
        before = {p: p.read_bytes() for p in paths}
        self.assertEqual(thin.thin_products([app, engine], LIPO), 5)
        for path in paths:
            self.assertLess(path.stat().st_size, len(before[path]))
            self.assertEqual(subprocess.check_output([LIPO, '-archs', path], text=True).split(), ['arm64'])
            self.assertEqual(path.stat().st_mode & 0o777, 0o755)
            fixtures.pkg.image(path)
        self.assertEqual(thin.thin_products([app, engine], LIPO), 0)

    def test_one_slice_fat_is_still_thinned(self):
        for magic in (b'\xca\xfe\xba\xbe', b'\xca\xfe\xba\xbf'):
            with self.subTest(magic=magic):
                path = self.root / magic.hex()
                universal(path, magic=magic, cpus=(0x100000c,))
                self.assertTrue(thin.thin_file(path, LIPO))
                thin.arm64(path)

    def test_swapped_fat_headers_fail_closed_if_backend_does_not_support_them(self):
        # LLVM 19 rejects swapped FAT headers; Darwin lipo may accept them.
        # Either a real arm64 output or an unchanged, rejected input is safe.
        for magic in (b'\xbe\xba\xfe\xca', b'\xbf\xba\xfe\xca'):
            path = self.root / magic.hex()
            universal(path, magic=magic, cpus=(0x100000c,))
            before = path.read_bytes()
            try:
                thin.thin_file(path, LIPO)
            except ValueError as exc:
                self.assertIn('Command failed', str(exc))
                self.assertEqual(path.read_bytes(), before)
            else:
                thin.arm64(path)

    def test_missing_arm64_and_command_failure_preserve_input(self):
        path = self.root / 'wrong'
        universal(path, cpus=(0x1000007,))
        before = path.read_bytes()
        with self.assertRaisesRegex(ValueError, 'lacks arm64'):
            thin.thin_file(path, LIPO)
        self.assertEqual(path.read_bytes(), before)
        with self.assertRaisesRegex(ValueError, 'Command failed'):
            thin.thin_file(path, '/bin/false')
        self.assertEqual(path.read_bytes(), before)
        self.assertFalse(list(self.root.glob('*.cloudthin*')))

    def test_missing_roots_and_symlinks_fail_closed(self):
        with self.assertRaisesRegex(ValueError, 'Missing'):
            thin.thin_products([self.root / 'missing'], LIPO)
        (self.root / 'escape').symlink_to('/etc/passwd')
        with self.assertRaisesRegex(ValueError, 'Symlink'):
            thin.thin_products([self.root], LIPO)

    def test_swift_runtime_actual_slice_preserves_install_name_and_original(self):
        swiftc = self.root / 'toolchain/usr/bin/swiftc'
        source = swiftc.parent.parent / 'lib/swift-5.5/iphoneos/libswiftCompatibilitySpan.dylib'
        source.parent.mkdir(parents=True)
        universal(source, kind=6)
        before = source.read_bytes()
        report = thin.prepare_runtime(self.root / 'runtime', LIPO, swiftc)
        dest = Path(report['prepared'])
        self.assertEqual(source.read_bytes(), before)
        self.assertNotEqual(source.read_bytes(), dest.read_bytes())
        self.assertEqual(fixtures.pkg.image(dest, 6)['installNames'], ['/usr/lib/swift/libswiftCompatibilitySpan.dylib'])
        with self.assertRaisesRegex(ValueError, 'absent or empty'):
            thin.prepare_runtime(self.root / 'runtime', LIPO, swiftc)

    def test_runtime_ambiguity_and_wrong_thin_architecture_fail(self):
        swiftc = self.root / 'toolchain/usr/bin/swiftc'
        for version in ('swift-5.5', 'swift-6.0'):
            source = swiftc.parent.parent / ('lib/' + version + '/iphoneos/libswiftCompatibilitySpan.dylib')
            source.parent.mkdir(parents=True)
            fixtures.macho(source, 6)
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            thin.prepare_runtime(self.root / 'runtime', LIPO, swiftc)
        wrong = self.root / 'x86'
        fixtures.macho(wrong)
        raw = bytearray(wrong.read_bytes()); struct.pack_into('<I', raw, 4, 0x1000007); wrong.write_bytes(raw)
        with self.assertRaisesRegex(ValueError, 'arm64'):
            thin.arm64(wrong)


if __name__ == '__main__':
    unittest.main()
