"""Portable structural/negative tests. Fake ldid is NOT signing evidence."""
import argparse
import importlib.util
import json
import io
import tarfile
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('cloud_package', ROOT / 'scripts/cloud-package.py')
pkg = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pkg)


def macho(path, kind=2, loads=(), platform=2):
    commands = [struct.pack('<6I', 0x32, 24, platform, 16 << 16, 17 << 16, 0)]
    for name in loads:
        raw = name.encode() + b'\0'
        size = (24 + len(raw) + 7) // 8 * 8
        commands.append(struct.pack('<6I', 0xc, size, 24, 0, 0, 0) + raw.ljust(size - 24, b'\0'))
    if kind == 6:
        name = b'/usr/lib/swift/libswiftCompatibilitySpan.dylib\0'
        size = (24 + len(name) + 7) // 8 * 8
        commands.append(struct.pack('<6I', 0xd, size, 24, 0, 0, 0) + name.ljust(size - 24, b'\0'))
    length = 32 + 72 + sum(len(c) for c in commands) + 16
    commands.insert(0, struct.pack('<II16s4Q4I', 0x19, 72, b'__TEXT', 0x100000000, 4096, 0, length, 7, 5, 0, 0))
    data = struct.pack('<8I', 0xfeedfacf, 0x100000c, 0, kind, len(commands), sum(map(len, commands)), 0, 0) + b''.join(commands) + b'\xc0\x03\x5f\xd6' * 4
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    path.chmod(0o755)


class CloudPackageTests(unittest.TestCase):
    def setUp(self):
        floor = patch.object(pkg, 'MINIMUM_IOS', '16.0')
        floor.start(); self.addCleanup(floor.stop)
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.products = self.root / 'app-products'
        self.app = self.products / 'ZengniuMinis.app'
        self.app.mkdir(parents=True)
        self.main = {'CFBundleIdentifier': 'com.zengniu.minis.app', 'CFBundleExecutable': 'ZengniuMinis', 'CFBundleShortVersionString': '1.15.16', 'CFBundleVersion': '42'}
        (self.app / 'Info.plist').write_bytes(plistlib.dumps(self.main))
        macho(self.app / 'ZengniuMinis')
        for name, (identifier, executable, ent) in pkg.EXTENSIONS.items():
            folder = self.app / 'PlugIns' / name
            folder.mkdir(parents=True)
            info = dict(self.main, CFBundleIdentifier=identifier, CFBundleExecutable=executable)
            (folder / 'Info.plist').write_bytes(plistlib.dumps(info))
            macho(folder / executable)
        self.engines = self.root / 'engine-products'
        for name in ['apelind'] + pkg.WORKERS:
            macho(self.engines / name)
        bundle = self.engines / 'kwwk_KWWKAI.bundle'
        bundle.mkdir()
        (bundle / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': 'test.worker.resources'}))
        (bundle / 'models.json').write_text('{"fixture":true}')
        self.runtime = self.root / 'runtime'
        macho(self.runtime / 'libswiftCompatibilitySpan.dylib', 6)

    def test_ios15_rejects_actual_ios16_macho(self):
        with patch.object(pkg, 'MINIMUM_IOS', '15.0'):
            with self.assertRaises(ValueError):
                pkg.image(self.app / 'ZengniuMinis')

    def test_ios15_accepts_actual_ios15_macho_fixture(self):
        path = self.app / 'ZengniuMinis'
        data = bytearray(path.read_bytes())
        offset = 32
        count = struct.unpack_from('<I', data, 16)[0]
        for _ in range(count):
            command, length = struct.unpack_from('<II', data, offset)
            if command == 0x32:
                struct.pack_into('<I', data, offset + 12, 15 << 16)
            offset += length
        path.write_bytes(data)
        with patch.object(pkg, 'MINIMUM_IOS', '15.0'):
            pkg.image(path)

    def test_ios15_rejects_bundle_with_newer_minimum(self):
        self.main['MinimumOSVersion'] = '16.0'
        (self.app / 'Info.plist').write_bytes(plistlib.dumps(self.main))
        with patch.object(pkg, 'MINIMUM_IOS', '15.0'):
            with self.assertRaisesRegex(pkg.PackageError, 'newer minimum OS'):
                pkg.validate_app(self.app, pkg.profile_data())

    def args(self, bootstrap='rootless'):
        return argparse.Namespace(format='deb', app_products_dir=self.products, app_xcresult=None,
                                  engine_products_dir=self.engines, engine_xcresult=None, swift_runtime_dir=self.runtime,
                                  bootstrap=bootstrap, version='1.15.16', output=self.root / 'output',
                                  ldid='ldid', dpkg_deb='dpkg-deb')

    def fake_run(self, command):
        # In-memory entitlement simulator only. dpkg and sh syntax checks remain real.
        if str(command[0]) == 'ldid':
            if str(command[1]).startswith('-S'):
                self.signatures[str(command[2])] = Path(str(command[1])[2:]).read_bytes()
                return b''
            return self.signatures[str(command[2])]
        return self.real_run(command)

    def mocked_package(self, args):
        self.signatures = {}
        self.real_run = pkg.run
        real_which = shutil.which
        with patch.object(pkg.platform, 'system', return_value='Darwin'), \
             patch.object(pkg.shutil, 'which', side_effect=lambda name: '/mock/ldid' if name == 'ldid' else real_which(name)), \
             patch.object(pkg, 'run', side_effect=self.fake_run):
            return pkg.dispatch(args)

    def test_app_identity_and_exact_extensions(self):
        self.assertEqual(len(pkg.validate_app(self.app, pkg.profile_data())), 4)
        (self.app / 'PlugIns/Unexpected.appex').mkdir()
        with self.assertRaisesRegex(pkg.PackageError, 'Exact three'):
            pkg.validate_app(self.app, pkg.profile_data())

    def test_executable_name_traversal_rejected(self):
        path = self.app / 'PlugIns/MinisShare.appex/Info.plist'
        info = plistlib.loads(path.read_bytes())
        info['CFBundleExecutable'] = '../../Minis'
        path.write_bytes(plistlib.dumps(info))
        with self.assertRaisesRegex(pkg.PackageError, 'executable mismatch'):
            pkg.validate_app(self.app, pkg.profile_data())

    def test_fake_header_simulator_and_unresolved_dependency(self):
        file = self.root / 'bad'
        file.write_bytes(b'\xcf\xfa\xed\xfe' + bytes(28))
        with self.assertRaises(ValueError):
            pkg.image(file)
        macho(file, platform=7)
        with self.assertRaisesRegex(ValueError, 'platform'):
            pkg.image(file)
        macho(self.app / 'ZengniuMinis', loads=('@rpath/missing.dylib',))
        with self.assertRaisesRegex(ValueError, 'unresolved strong'):
            pkg.dyld_module().audit_payload(self.products, '')

    def test_header_only_image_rejected(self):
        file = self.root / 'header'
        file.write_bytes(struct.pack('<8I', 0xfeedfacf, 0x100000c, 0, 2, 1, 24, 0, 0) + struct.pack('<6I', 0x32, 24, 2, 16 << 16, 17 << 16, 0))
        with self.assertRaisesRegex(pkg.PackageError, '__TEXT'):
            pkg.image(file)

    def test_symlink_and_rogue_executable_rejected(self):
        (self.app / 'escape').symlink_to('/etc/passwd')
        with self.assertRaisesRegex(pkg.PackageError, 'Symlink'):
            pkg.validate_app(self.app, pkg.profile_data())
        (self.app / 'escape').unlink()
        macho(self.app / 'rogue')
        with self.assertRaisesRegex(pkg.PackageError, 'Unreviewed executable'):
            pkg.validate_app(self.app, pkg.profile_data())

    def test_ldid_readback_must_match(self):
        ent = ROOT / 'Packaging/MinisDevKit/Daemon.entitlements'
        with patch.object(pkg, 'run', side_effect=[b'', plistlib.dumps({})]):
            with self.assertRaisesRegex(pkg.PackageError, 'read-back mismatch'):
                pkg.sign(self.app / 'ZengniuMinis', ent, 'ldid')

    @unittest.skipUnless(shutil.which('dpkg-deb'), 'requires real dpkg-deb')
    def test_both_debs_extract_real_archive_mock_signer(self):
        args = self.args('both')
        args.output.mkdir()  # Coordinator pre-creates empty output.
        report = self.mocked_package(args)
        self.assertEqual(len(report['packages']), 2)
        for flavor, arch, prefix in [('rootless', 'iphoneos-arm64', 'var/jb/'), ('roothide', 'iphoneos-arm64e', '')]:
            deb = next(args.output.glob('*_' + arch + '.deb'))
            # Real dpkg emits the actual archive; do not restore mtimes on host mounts.
            def members(flag):
                raw = subprocess.run(['dpkg-deb', flag, str(deb)], check=True, capture_output=True).stdout
                with tarfile.open(fileobj=io.BytesIO(raw)) as archive:
                    return {m.name.removeprefix('./'): archive.extractfile(m).read() for m in archive if m.isfile()}
            payload = members('--fsys-tarfile')
            worker = prefix + 'usr/libexec/zengniu-minis-devkit/'
            self.assertIn(prefix + 'usr/libexec/zengniu-minis-devkitd', payload)
            self.assertEqual(payload[worker + 'kwwk_KWWKAI.bundle/models.json'], b'{"fixture":true}')
            self.assertIn(worker + 'libswiftCompatibilitySpan.dylib', payload)
            control = members('--ctrl-tarfile')
            fields = dict(line.split(': ', 1) for line in control['control'].decode().splitlines() if ': ' in line)
            self.assertEqual(fields['Package'], 'com.zengniu.minis.app')
            self.assertNotIn('Conflicts', fields)
            self.assertNotIn('Replaces', fields)
            self.assertIn(prefix + 'Applications/ZengniuMinis.app/ZengniuMinis', payload)
            self.assertIn(prefix + 'etc/profile.d/com.zengniu.minis.devkit.sh', payload)
            for old_path in ('Applications/Minis.app/', 'usr/libexec/minis-devkit/', 'usr/libexec/minis-devkitd', 'etc/profile.d/dev.openminis.devkit.sh', 'Library/LaunchDaemons/dev.openminis.devkitd.plist', 'usr/share/minis-devkit/'):
                self.assertFalse(any(path.startswith(prefix + old_path) for path in payload), old_path)
            self.assertFalse(any(path.startswith(prefix + 'usr/bin/') or path.startswith(prefix + 'usr/local/bin/') for path in payload))
            for name in ('postinst', 'prerm', 'postrm'):
                expected = (ROOT / 'Packaging/MinisDevKit' / name).read_bytes().replace(b'@PREFIX@', ('/var/jb' if flavor == 'rootless' else '').encode())
                self.assertEqual(control[name], expected)
            launch = plistlib.loads(payload[prefix + 'Library/LaunchDaemons/com.zengniu.minis.devkitd.plist'])
            self.assertEqual(launch['ProgramArguments'][0], ('/var/jb' if prefix else '') + '/usr/libexec/zengniu-minis-devkitd')
        self.assertFalse(report['deviceValidated'])

    def test_missing_worker_bundle_and_changed_identity_fail(self):
        shutil.rmtree(self.engines / 'kwwk_KWWKAI.bundle')
        with self.assertRaisesRegex(pkg.PackageError, 'kwwk_KWWKAI'):
            self.mocked_package(self.args())
        self.assertFalse(self.args().output.exists())

    def test_unsigned_app_tar_is_explicit_and_app_only(self):
        args = self.args(None)
        args.format = 'unsigned-app-tar'
        args.engine_products_dir = args.engine_xcresult = args.swift_runtime_dir = None
        report = self.mocked_package(args)
        self.assertFalse(report['signedEntitlementsReadBack'])
        with tarfile.open(args.output / report['artifact']) as archive:
            self.assertIn('ZengniuMinis.app/ZengniuMinis', archive.getnames())
            self.assertFalse(any('zengniu-minis-devkitd' in name for name in archive.getnames()))

    def test_both_failure_does_not_publish_first_package(self):
        args = self.args('both')
        original = pkg.package
        def fail_second(child):
            if child.bootstrap == 'roothide':
                raise pkg.PackageError('injected second-bootstrap failure')
            return original(child)
        with patch.object(pkg, 'package', side_effect=fail_second):
            with self.assertRaisesRegex(pkg.PackageError, 'second-bootstrap'):
                self.mocked_package(args)
        self.assertFalse(args.output.exists())

    def test_nonempty_output_rejected(self):
        args = self.args()
        args.output.mkdir()
        (args.output / 'stale.deb').write_bytes(b'stale')
        with self.assertRaisesRegex(pkg.PackageError, 'empty directory'):
            self.mocked_package(args)
        self.assertEqual((args.output / 'stale.deb').read_bytes(), b'stale')

    def test_rootless_rpath_rejected_in_roothide(self):
        # Shared dyld audit explicitly rejects a rootless path in RootHide.
        file = self.app / 'ZengniuMinis'
        raw = file.read_bytes()
        header = list(struct.unpack_from('<8I', raw))
        string = b'/var/jb/usr/lib\0'
        length = (12 + len(string) + 7) // 8 * 8
        command = struct.pack('<3I', 0x8000001c, length, 12) + string.ljust(length - 12, b'\0')
        end = 32 + header[5]
        header[4] += 1
        header[5] += length
        file.write_bytes(struct.pack('<8I', *header) + raw[32:end] + command + raw[end:])
        with self.assertRaisesRegex(ValueError, 'Rootless runpath'):
            pkg.dyld_module().audit_payload(self.products, '')

    def test_unreviewed_global_paths_cannot_be_packaged(self):
        p = pkg.profile_data()
        for prefix in ('', '/var/jb'):
            lead = prefix.lstrip('/') + ('/' if prefix else '')
            for path in ('Applications/Minis.app/Minis', 'usr/bin/minis', 'usr/local/bin/minis-open', 'usr/libexec/minis-devkitd', 'etc/profile.d/dev.openminis.devkit.sh'):
                with self.subTest(prefix=prefix, path=path), self.assertRaisesRegex(pkg.PackageError, 'colliding'):
                    pkg.isolated_layout([lead + path], p, prefix)

    def test_signed_application_is_last_and_stale_metadata_removed(self):
        code = self.app / '_CodeSignature'
        code.mkdir(); (code / 'CodeResources').write_bytes(b'stale Xcode seal')
        (self.app / 'embedded.mobileprovision').write_bytes(b'stale profile')
        report = self.mocked_package(self.args())
        self.assertTrue(report['identity']['isolatedInstallLayoutVerified'])
        self.assertEqual(report['identity']['deviceGlobalCommandAliases'], [])
        signed = report['signedImages']
        self.assertTrue(signed[-1]['path'].endswith('/Applications/ZengniuMinis.app/ZengniuMinis'))
        ids = {r['entitlements'].get('application-identifier') for r in signed if 'application-identifier' in r['entitlements']}
        self.assertIn('com.zengniu.minis.devkitd', ids)
        for worker in ('environment', 'build', 'agent', 'diagnostics', 'log-reader'):
            self.assertIn('com.zengniu.minis.devkit-' + worker, ids)
        members = pkg.deb_inventory(self.args().output / report['artifact'])
        self.assertFalse(any('_CodeSignature/' in name or name.endswith('embedded.mobileprovision') for name in members))
        self.assertEqual((code / 'CodeResources').read_bytes(), b'stale Xcode seal')

    def test_original_app_identity_is_rejected_even_with_new_filename(self):
        info = dict(self.main, CFBundleIdentifier='com.openminis.app')
        (self.app / 'Info.plist').write_bytes(plistlib.dumps(info))
        with self.assertRaisesRegex(pkg.PackageError, 'App identity mismatch'):
            pkg.validate_app(self.app, pkg.profile_data())

    def test_package_version_mismatch_rejected_before_signing(self):
        args = self.args()
        args.version = '1.15.7'
        with patch.object(pkg.platform, 'system', return_value='Darwin'):
            with self.assertRaisesRegex(pkg.PackageError, 'display version must exactly match'):
                pkg.package(args)

    def test_linux_production_entry_refuses(self):
        with patch.object(pkg.platform, 'system', return_value='Linux'):
            with self.assertRaisesRegex(pkg.PackageError, 'macOS'):
                pkg.package(self.args())

    def test_xcresult_failure_rejected(self):
        path = self.root / 'test.xcresult'
        path.mkdir()
        with patch.object(pkg, 'run', return_value=b'{"status":"failed","errorCount":1}'):
            with self.assertRaisesRegex(pkg.PackageError, 'successful Xcode'):
                pkg.xcresult(path)


if __name__ == '__main__':
    unittest.main()
