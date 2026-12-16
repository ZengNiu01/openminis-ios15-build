#!/usr/bin/env python3
"""stdlib regressions: python3 -m unittest discover -s tools/apelin-tests -v"""
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location('apelin_preflight', ROOT / 'tools/apelin-preflight.py')
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class ParserTests(unittest.TestCase):
    def test_comments_quotes_array_and_relative_path(self):
        data = MODULE.parse_pbx('// !$*UTF8*$!\n{ a = (x, "a b",); b = ../../DevKit/Apelin; /* ignore */ c = "line\\nnext"; }')
        self.assertEqual(data, {'a': ['x', 'a b'], 'b': '../../DevKit/Apelin', 'c': 'line\nnext'})

    def test_duplicate_and_truncation_rejected(self):
        for value in ('{ a = 1; a = 2; }', '{ a = (a, b', '{ a = b; } garbage'):
            with self.subTest(value=value), self.assertRaises(MODULE.ProjectError):
                MODULE.parse_pbx(value)

    def test_synchronized_fixture_target_exclusions(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            (root / 'Group/Tests').mkdir(parents=True)
            for file in ('A.swift', 'Bridge.m', 'Tests/DoNotCompile.swift', 'README.md'):
                (root / 'Group' / file).write_text('fixture')
            obj = MODULE.Project.__new__(MODULE.Project)
            obj.objects = {'group': {'exceptions': ['exception'], 'explicitFolders': []}, 'exception': {'target': 'app', 'membershipExceptions': ['Tests', 'README.md']}}
            obj.paths, obj.issues = {'group': root / 'Group'}, []
            record = {key: [] for key in ('sources', 'headers', 'resources', 'synchronizedGroups')}
            obj._synchronized(record, 'app', 'group')
            self.assertEqual([Path(item['paths'][0]).name for item in record['sources']], ['A.swift', 'Bridge.m'])
            self.assertEqual(record['resources'], [])


class NativeFixtureTests(unittest.TestCase):
    def inspect(self, root, path, kind):
        return MODULE.inspect_native(root, {'path': path, 'kind': kind, 'producer': 'fixture producer'})

    def test_archive_marker_is_not_a_valid_library(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            for content in (b'', b'fake library', b'!<arch>\n'):
                (root / 'lib.a').write_bytes(content)
                self.assertEqual(self.inspect(root, 'lib.a', 'archive')['status'], 'blocked')

    def test_fakefs_layout_and_unsafe_zip(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            path = root / 'rootfs.zip'
            path.write_bytes(b'not a zip')
            self.assertEqual(self.inspect(root, path.name, 'rootfs')['status'], 'blocked')
            cases = [(['bin/sh'], 'blocked'), (['alpine-rootfs/meta.db', 'alpine-rootfs/data/x'], 'observed'), (['alpine-rootfs/meta.db', 'alpine-rootfs/data/x', '../escape'], 'blocked')]
            for members, status in cases:
                with zipfile.ZipFile(path, 'w') as archive:
                    for member in members:
                        archive.writestr(member, 'fixture only, not runtime-validated')
                self.assertEqual(self.inspect(root, path.name, 'rootfs')['status'], status)

    def test_xcframework_rejects_simulator_only(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            framework = root / 'Rclone.xcframework'
            framework.mkdir()
            info = {'AvailableLibraries': [{'LibraryIdentifier': 'ios-arm64-simulator', 'LibraryPath': 'lib.a', 'SupportedPlatform': 'ios', 'SupportedPlatformVariant': 'simulator', 'SupportedArchitectures': ['arm64']}]}
            (framework / 'Info.plist').write_bytes(plistlib.dumps(info))
            self.assertEqual(self.inspect(root, framework.name, 'xcframework')['status'], 'blocked')


class ExternalTests(unittest.TestCase):
    def test_missing_environment_is_blocked(self):
        checks = MODULE.external_checks(ROOT, {})
        self.assertTrue(any(check['status'] == 'blocked' for check in checks))

    def test_bootstrap_and_no_preexisting_package(self):
        with tempfile.TemporaryDirectory() as name:
            folder = Path(name)
            for bootstrap, architecture, prefix in (('rootless', 'iphoneos-arm64', '/var/jb'), ('roothide', 'iphoneos-arm64e', '')):
                env = {'APELIN_PROJECT_ROOT': str(ROOT), 'APELIN_PACKAGE_DIR': str(folder), 'TMPDIR': str(folder), 'APELIN_BOOTSTRAP': bootstrap, 'APELIN_ARCHITECTURE': architecture, 'APELIN_PREFIX': prefix, 'APELIN_BUILD_ID': 'fixture', 'APELIN_CONFIGURATION': 'release'}
                checks = MODULE.external_checks(ROOT, env)
                self.assertTrue(all(check['status'] == 'observed' for check in checks), checks)
                for count in (1, 2):
                    (folder / ('old%d.deb' % count)).write_bytes(b'not a package')
                    output = next(check for check in MODULE.external_checks(ROOT, env) if check['id'] == 'external.package-output')
                    self.assertEqual(output['status'], 'blocked')
                for path in folder.iterdir():
                    path.unlink()
                env['APELIN_ARCHITECTURE'] = 'wrong'
                self.assertEqual(next(check for check in MODULE.external_checks(ROOT, env) if check['id'] == 'external.bootstrap')['status'], 'blocked')


class ActualProjectTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.project = MODULE.Project(ROOT / 'src/ios/Minis.xcodeproj/project.pbxproj')
        cls.targets = cls.project.inventory('Minis', 'Release')

    def test_exact_app_and_extension_closure(self):
        self.assertEqual([target['name'] for target in self.targets], ['MinisShare', 'AgentWidgetExtension', 'MinisFileProvider', 'Minis'])
        self.assertTrue(all('test' not in target['productType'].lower() for target in self.targets))
        main = self.targets[-1]
        self.assertGreaterEqual(len(main['sources']), 690)
        paths = [path for item in main['sources'] for path in item['paths']]
        self.assertFalse(any('/DevelopmentKit/Tests/' in path for path in paths))
        self.assertFalse(any('/MinisTests/' in path or '/MinisUITests/' in path or '/AgentWidget/' in path or '/ShareExtension/' in path for path in paths))
        # Xcode intentionally shares two FileProvider support files with Minis;
        # exclude extension entry points, not every file in that directory.
        self.assertFalse(any(Path(path).name == 'FileProviderExtension.swift' for path in paths))
        self.assertTrue(any(Path(path).name == 'AppGroupChangeWatcher.swift' for path in paths))
        group = next(group for group in main['synchronizedGroups'] if group['path'].endswith('/DevelopmentKit'))
        self.assertIn('Tests', group['excluded'])
        self.assertIn('Minis-Jailbreak.entitlements', group['excluded'])
        self.assertTrue({'ApelinCore', 'ApelinProtocol'} <= {package['product'] for package in main['packages']})

    def test_check_and_build_never_silent_success(self):
        with tempfile.TemporaryDirectory() as name:
            report = Path(name) / 'report.json'
            for arguments in (['--check'], ['--build'], ['--build', '--external']):
                command = ['sh', str(ROOT / 'build-apelin.sh'), '--json', '--report', str(report)] + arguments
                result = subprocess.run(command, capture_output=True, text=True, timeout=90)
                self.assertEqual(result.returncode, 2, result.stderr)
                data = json.loads(result.stdout)
                self.assertFalse(data['buildReady'])
                self.assertFalse(data['buildAttempted'])
                self.assertEqual(data['artifactsProduced'], [])
                self.assertEqual(data['adapterStatus'], 'preflight-only')
                self.assertEqual(json.loads(report.read_text()), data)

    def test_external_script_does_not_publish_deb(self):
        with tempfile.TemporaryDirectory() as name:
            env = os.environ.copy()
            env.update(APELIN_PROJECT_ROOT=str(ROOT), APELIN_PACKAGE_DIR=name, TMPDIR=name, APELIN_BUILD_ID='fixture', APELIN_CONFIGURATION='release', APELIN_BOOTSTRAP='rootless', APELIN_ARCHITECTURE='iphoneos-arm64', APELIN_PREFIX='/var/jb')
            package = Path(name) / 'existing.deb'
            package.write_bytes(b'do not overwrite')
            result = subprocess.run(['sh', str(ROOT / 'scripts/apelin-build.sh'), '--json'], env=env, capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertEqual(list(Path(name).glob('*.deb')), [package])
            self.assertEqual(package.read_bytes(), b'do not overwrite')
            checks = json.loads(result.stdout)['checks']
            self.assertTrue(any(check['id'] == 'external.package-output' and check['status'] == 'blocked' for check in checks))


if __name__ == '__main__':
    unittest.main()
