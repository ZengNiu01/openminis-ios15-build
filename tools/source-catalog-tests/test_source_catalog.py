#!/usr/bin/env python3
"""No Swift, Apple SDK, network, or native build success is assumed by tests."""
import copy
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location('source_catalog', ROOT / 'tools/minis-source-catalog.py')
M = importlib.util.module_from_spec(SPEC); SPEC.loader.exec_module(M)


def pin(ident='swiftanthropic', revision='a' * 40, version='2.2.0', url=None):
    return dict(identity=ident, kind='remoteSourceControl',
                location=url or 'https://github.com/jamesrochabrun/SwiftAnthropic',
                state=dict(revision=revision, version=version))


class CatalogTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.project = M.load_project(ROOT)
        cls.inventory = cls.project.inventory('Minis', 'Release')

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        for name in (M.PROJECT, 'tools/apelin-preflight.py', 'tools/minis-source-catalog.py'):
            dst = self.root / name; dst.parent.mkdir(parents=True, exist_ok=True); shutil.copyfile(ROOT / name, dst)
        for name in ('ApelinKit', 'ApelinFormats', 'ApelinToolchain'):
            for file in ('Package.swift', 'Package.resolved'):
                src = ROOT / 'DevKit/Apelin/Packages' / name / file
                dst = self.root / src.relative_to(ROOT); dst.parent.mkdir(parents=True, exist_ok=True); shutil.copyfile(src, dst)
        source_lock = ROOT / 'deps/local-swift59/SOURCE-LOCK.json'
        for name in ('SOURCE-LOCK.json', 'libarchive.xcframework/Package.swift'):
            src = source_lock.parent / name
            dst = self.root / 'deps/local-swift59' / name
            dst.parent.mkdir(parents=True, exist_ok=True); shutil.copyfile(src, dst)
        class Project:
            base = self.root / 'src/ios'
            issues = []
            def inventory(inner, *args):
                return copy.deepcopy(self.inventory)
        self.fake = Project()

    def generate(self, **kwargs):
        with patch.object(M, 'load_project', return_value=self.fake):
            return M.generate(self.root, **kwargs)

    def lock(self, rows=None):
        dst = self.root / M.APP_LOCK; dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_text(json.dumps(dict(version=3, pins=rows if rows is not None else self.all_direct_pins())))
        return dst

    def all_direct_pins(self):
        refs = {p['reference']: p['package'] for t in self.inventory for p in t['packages']
                if p['package']['isa'] == 'XCRemoteSwiftPackageReference'}
        rows = []
        for n, ref in enumerate(refs.values(), 1):
            url = ref['repositoryURL']; req = ref['requirement']
            rows.append(pin(M.identity(url), str(n) * 40, req.get('version', req.get('minimumVersion')), url))
        return rows

    def test_all_actual_direct_products_and_pins_are_covered(self):
        self.lock(); report = self.generate()
        self.assertTrue(report['lockValidationPassed'])
        self.assertEqual(len(report['directPackages']), 5)
        self.assertEqual(set(report['requiredProducts']), {'ApelinCore', 'ApelinProtocol', 'SwiftAnthropic',
                         'cmark-gfm', 'cmark-gfm-extensions', 'SwiftMath', 'RealTimeCutVADLibrary'})
        rows = [d for d in report['directPackages'] if d['kind'] != 'local-source']
        self.assertEqual({d['identity'] for d in rows}, {p['identity'] for p in self.all_direct_pins()})
        self.assertTrue(all(d['pin']['revision'] and d['pin']['location'] for d in rows))
        self.assertFalse(report['sourceGraphComplete']); self.assertFalse(report['completeBuildRecipe'])

    def test_missing_main_lock_never_borrows_embedded_cmark(self):
        report = self.generate()
        self.assertFalse(report['lockValidationPassed'])
        self.assertTrue(all(d['pin'] is None for d in report['directPackages']))
        self.assertIn('main-app Package.resolved missing', '\n'.join(report['blockers']))

    def test_missing_one_direct_pin_fails_gate(self):
        self.lock(self.all_direct_pins()[:-1]); self.assertFalse(self.generate()['lockValidationPassed'])

    def test_revision_requires_full_lowercase_hash(self):
        for rev in ('abc', 'A' * 40, 'x' * 64, 'a' * 41, ''):
            with self.subTest(revision=rev):
                with self.assertRaises(M.CatalogError): M.read_lock(self.lock([pin(revision=rev)]))
        self.assertEqual(M.read_lock(self.lock([pin(revision='a' * 64)]))[0]['revision'], 'a' * 64)

    def test_duplicate_identity_even_same_revision_is_rejected(self):
        with self.assertRaisesRegex(M.CatalogError, 'duplicate identity'):
            M.read_lock(self.lock([pin(), pin()]))
        with self.assertRaisesRegex(M.CatalogError, 'duplicate identity'):
            M.read_lock(self.lock([pin(), pin(revision='b' * 40)]))

    def test_wrong_url_same_identity_not_accepted(self):
        rows = self.all_direct_pins()
        for row in rows:
            if row['identity'] == 'swiftanthropic': row['location'] = 'https://github.com/Other/SwiftAnthropic.git'
        self.lock(rows); report = self.generate()
        self.assertFalse(report['lockValidationPassed'])
        self.assertIn('direct pin location mismatch: swiftanthropic', report['errors'])

    def test_no_upgrade_or_out_of_range_pin(self):
        rows = self.all_direct_pins()
        for row in rows:
            if row['identity'] == 'swiftanthropic': row['state']['version'] = '2.3.0'
        path = self.lock(rows); before = path.read_bytes(); report = self.generate()
        self.assertFalse(report['lockValidationPassed']); self.assertEqual(path.read_bytes(), before)
        self.assertIn('direct pin violates PBX requirement: swiftanthropic', report['errors'])
        self.assertFalse(M.pin_matches(dict(version='2.0.0'), dict(kind='upToNextMajorVersion', minimumVersion='1.0.0')))

    def test_local_apelin_core_protocol_not_worker_graph(self):
        report = self.generate(); row = next(x for x in report['localPackages'] if x['identity'] == 'apelinkit')
        self.assertEqual(row['selectedTargetClosure']['targets'], ['ApelinCore', 'ApelinProtocol'])
        self.assertTrue(row['selectedTargetClosure']['swiftPMResolutionMayStillReadAllPackageDependencies'])
        self.assertEqual({p['identity'] for p in report['packages'] if p['revision']}, {'libarchive.xcframework', 'libgit2.xcframework'})
        self.assertTrue(all(not p['mainAppLocked'] for p in report['packages']))

    def test_local_paths_allow_real_siblings_but_no_escape_absolute_or_symlink(self):
        base = self.root / 'src/ios'; allowed = self.root / 'DevKit/Apelin/Packages'
        path = M.local_path(self.root, base, '../../DevKit/Apelin/Packages/ApelinKit', allowed)
        self.assertEqual(path.name, 'ApelinKit')
        for text in ('/tmp/ApelinKit', '../../../../tmp/nope', '$(HOME)/ApelinKit', '../../tools'):
            with self.subTest(path=text), self.assertRaises(M.CatalogError): M.local_path(self.root, base, text, allowed)
        (allowed / 'Linked').symlink_to(allowed / 'ApelinKit', target_is_directory=True)
        with self.assertRaisesRegex(M.CatalogError, 'symlink'):
            M.local_path(self.root, allowed, 'Linked', allowed)

    def test_reviewed_source_port_boundary_and_manifest_hash(self):
        base = self.root / 'DevKit/Apelin/Packages/ApelinFormats'
        text = '../../../../deps/local-swift59/libarchive.xcframework'
        path = M.local_dependency_path(self.root, base, text)
        self.assertEqual(path, self.root / 'deps/local-swift59/libarchive.xcframework')
        (path / 'Package.swift').write_text('// tampered source port\n')
        with self.assertRaisesRegex(M.CatalogError, 'manifest hash mismatch'):
            M.local_dependency_path(self.root, base, text)
        for target in ('../../../../deps/arbitrary', '../../../../tools', '/tmp/package'):
            with self.subTest(path=target), self.assertRaises(M.CatalogError):
                M.local_dependency_path(self.root, base, target)

    def test_reviewed_source_port_lock_is_mandatory(self):
        base = self.root / 'DevKit/Apelin/Packages/ApelinFormats'
        (self.root / 'deps/local-swift59/SOURCE-LOCK.json').unlink()
        with self.assertRaisesRegex(M.CatalogError, 'lock missing'):
            M.local_dependency_path(self.root, base, '../../../../deps/local-swift59/libarchive.xcframework')

    def test_embedded_lock_cannot_be_passed_as_main_lock(self):
        with self.assertRaisesRegex(M.CatalogError, 'embedded locks cannot substitute'):
            self.generate(lock=self.root / 'DevKit/Apelin/Packages/ApelinKit/Package.resolved')

    def test_main_inner_revision_conflict_is_visible_and_blocks_gate(self):
        self.lock(); rows = self.all_direct_pins(); rows[0]['state']['revision'] = 'f' * 40
        path = self.root / 'DevKit/Apelin/Extra/Package.resolved'; path.parent.mkdir(parents=True)
        path.write_text(json.dumps(dict(version=2, pins=[rows[0]])))
        report = self.generate(); self.assertFalse(report['lockValidationPassed'])
        self.assertIn(rows[0]['identity'], [r['identity'] for r in report['identityConflicts']])
        self.assertTrue(any('main/embedded' in b for b in report['blockers']))

    def test_manifest_binary_macro_plugin_are_transparent_not_downloaded(self):
        manifest = b'''// swift-tools-version: 5.9
        import PackageDescription
        let p = Package(name: "Fixture", dependencies: [
            .package(url: "https://github.com/apple/swift-syntax.git", exact: "509.0.0")
        ], targets: [
            .binaryTarget(name: "VAD", url: "https://example.org/huge.zip", checksum: "abcd"),
            .macro(name: "Expand", dependencies: []),
            .plugin(name: "Generate", capability: .buildTool()),
        ])
        // .binaryTarget(name: "Commented", url: "https://invalid", checksum: "fake")
        '''
        row = M.scan_manifest(manifest)
        self.assertEqual({r['kind'] for r in row['restrictions']}, {'binaryTarget', 'macro', 'plugin'})
        self.assertEqual(len(row['restrictions']), 3)
        self.assertTrue(all(not r['downloaded'] and not r['usableOnDeviceVerified'] for r in row['restrictions']))
        self.assertFalse(row['semanticClosureVerified'])
        self.assertEqual(row['dependencies'][0]['requirement'], {'exact': '509.0.0'})

    def test_computed_and_conditional_manifests_remain_partial(self):
        row = M.scan_manifest(b'''// swift-tools-version: 5.9
        #if os(Linux)
        let p = Package(dependencies: [.package(url: location, from: version)])
        #endif
        ''')
        self.assertIn('nonliteral .package declaration', row['limitations'])
        self.assertTrue(any('conditional' in s for s in row['limitations']))
        self.assertFalse(row['semanticClosureVerified'])

    def test_manifest_cache_hash_and_url_are_checked(self):
        p = M.read_lock(self.lock([pin()]))[0]
        cache = self.root / 'cache'; cache.mkdir()
        key = M.sha(M.canonical([M.repository(p['location']), p['revision']]))
        url = 'https://raw.githubusercontent.com/jamesrochabrun/swiftanthropic/' + 'a' * 40 + '/Package.swift'
        content = '// swift-tools-version: 5.9\nlet p = Package(name: "X", targets: [])\n'
        record = dict(url=url, revision=p['revision'], content=content, sha256=M.sha(content.encode()))
        target = cache / (key + '.json'); target.write_text(json.dumps(record))
        row = M.read_remote_manifest(p, cache, False, 1)
        self.assertEqual(row['status'], 'observed')
        self.assertIn('NOT source-tree', row['checksumScope'])
        record['sha256'] = '0' * 64; target.write_text(json.dumps(record))
        with self.assertRaisesRegex(M.CatalogError, 'cache hash mismatch'): M.read_remote_manifest(p, cache, False, 1)

    def test_network_failure_is_explicit_and_does_not_fetch_assets(self):
        p = M.read_lock(self.lock([pin()]))[0]
        with patch.object(M.urllib.request, 'urlopen', side_effect=OSError('offline')) as request:
            row = M.read_remote_manifest(p, None, True, 1)
        self.assertEqual(row['status'], 'unavailable'); self.assertTrue(row['attempted'])
        self.assertTrue(row['url'].endswith('/' + 'a' * 40 + '/Package.swift'))
        self.assertEqual(request.call_count, 1)

    def test_manifest_transitive_pin_constraint_is_not_silently_relaxed(self):
        p = dict(version='1.0.0', branch=None, revision='a' * 40)
        self.assertTrue(M.manifest_pin_matches(p, {'from': '1.0.0'}))
        self.assertFalse(M.manifest_pin_matches(p, {'from': '2.0.0'}))
        self.assertFalse(M.manifest_pin_matches(p, {'exact': '1.0.1'}))
        with self.assertRaises(M.CatalogError): M.manifest_pin_matches(p, {})

    def test_catalog_verification_rejects_omission_and_fake_success(self):
        self.lock(); actual = self.generate(); M.verify_catalog(actual, self.generate())
        for field in ('directPackages', 'packages', 'requiredProducts'):
            bad = copy.deepcopy(actual); bad[field].pop()
            with self.subTest(field=field), self.assertRaises(M.CatalogError): M.verify_catalog(bad, actual)
        for field in ('sourceBuildReady', 'sourceGraphComplete', 'compilationSucceeded', 'completeBuildRecipe'):
            bad = copy.deepcopy(actual); bad[field] = True
            with self.subTest(field=field), self.assertRaises(M.CatalogError): M.verify_catalog(bad, actual)

    def test_generator_records_transitive_edges_and_requires_existing_pins(self):
        self.lock()
        def manifest(p, *args):
            content = b'let p = Package(name: "Plain", targets: [])'
            if p['identity'] == 'swiftanthropic':
                content = b'''let p = Package(name: "A", dependencies: [
                  .package(url: "https://github.com/apple/swift-collections.git", from: "1.0.0")
                ], targets: [.macro(name: "M", dependencies: [])])'''
            return dict(status='observed', url=p['location'] + '/' + p['revision'], revision=p['revision'],
                        sha256=M.sha(content), analysis=M.scan_manifest(content))
        with patch.object(M, 'read_remote_manifest', side_effect=manifest):
            report = self.generate()
        self.assertIn('observed transitive dependency lacks main-app lock pin: swift-collections', report['blockers'])
        self.assertIn('binary/macro/plugin requires reviewed device/host handling: swiftanthropic', report['blockers'])
        read = next(r for r in report['manifestReads'] if r['identity'] == 'swiftanthropic')
        self.assertEqual(read['analysis']['dependencies'][0]['identity'], 'swift-collections')
        self.assertIsNone(read['analysis']['dependencies'][0]['pin'])
        bad = copy.deepcopy(report); bad['packages'][3]['restrictionsVerified'] = True
        with self.assertRaises(M.CatalogError): M.verify_catalog(bad, report)
        bad = copy.deepcopy(report); bad['manifestReads'] = []
        with self.assertRaises(M.CatalogError): M.verify_catalog(bad, report)
        self.assertFalse(report['sourceGraphComplete'])

    def test_catalog_cannot_hide_unknown_artifacts_or_lock_failures(self):
        report = self.generate()
        for field, value in (('blockers', []), ('warnings', []), ('lockValidationPassed', True)):
            bad = copy.deepcopy(report); bad[field] = value
            # warnings may legitimately be empty in this deliberately small fixture.
            if bad[field] != report[field]:
                with self.subTest(field=field), self.assertRaises(M.CatalogError): M.verify_catalog(bad, report)
        bad = copy.deepcopy(report); bad['packages'][0]['restrictions'] = []
        with self.assertRaises(M.CatalogError): M.verify_catalog(bad, report)
        bad = copy.deepcopy(report); del bad['compilationSucceeded']
        with self.assertRaises(M.CatalogError): M.verify_catalog(bad, report)

    def test_real_project_missing_lock_gate_is_nonzero(self):
        result = subprocess.run([sys.executable, str(ROOT / 'tools/minis-source-catalog.py'),
                                 '--validate-lock', '--output', str(self.root / 'real-report.json')], capture_output=True, text=True)
        self.assertEqual(result.returncode, 2, result.stderr)
        report = json.loads((self.root / 'real-report.json').read_text())
        self.assertFalse(report['lockValidationPassed']); self.assertFalse(report['sourceBuildReady'])


if __name__ == '__main__':
    unittest.main()
