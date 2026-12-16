"""Host fixture tests only: no Swift/SDK/device build is claimed."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock

PATH = Path(__file__).resolve().parents[1] / 'devkit-cache-build.py'
SPEC = importlib.util.spec_from_file_location('cache_producer', PATH)
M = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(M)

SELECTED = [
    {'target': 'Apelind', 'products': ['ApelinCore', 'ApelinProtocol', 'ApelinToolHost', 'ApelinToolCore']},
    {'target': 'WorkerAgent', 'products': ['ApelinAgentWorker']},
]


class PlanTests(unittest.TestCase):
    def test_wrapper_uses_explicit_static_products_and_no_engine_sources(self):
        text = M.wrapper_text(Path('/vendor'), SELECTED)
        self.assertIn('type: .static', text)
        self.assertIn('.product(name: "ApelinAgentWorker", package: "ApelinAgent")', text)
        self.assertIn('.package(path: "/vendor/Packages/ApelinKit")', text)
        self.assertNotIn('Apelind/main.swift', text)
        self.assertNotIn('Workers/Agent/main.swift', text)
        self.assertNotIn('Runestone', text)

    def test_plan_real_product_commands_have_device_sdk_and_resolution_lock(self):
        commands, show = M.swift_commands(Path('/device/bin/swift'), Path('/work/Package'), Path('/work/.build'), Path('/sdk'), 'arm64-apple-ios16.0', 'Release', SELECTED)
        self.assertEqual(len(commands), 2)
        self.assertIn('--disable-automatic-resolution', commands[0])
        self.assertIn('arm64-apple-ios16.0', commands[0])
        self.assertEqual(commands[1][-1], 'DevKitCache_WorkerAgent')
        self.assertEqual(show[-1], '--show-bin-path')
        self.assertNotIn('xcodebuild', commands[0])

    def test_missing_source_catalog_is_explicit_blocker(self):
        sources, blockers = M.load_catalog(None)
        self.assertFalse(sources)
        self.assertTrue(blockers)

    def test_binary_and_plugin_graph_is_not_called_source_built(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            package = root / 'Packages/ApelinKit'
            package.mkdir(parents=True)
            (package / 'Package.swift').write_text('.package(url: "https://example.test/dep.git", from: "1.0.0")\n.binaryTarget(name: "Binary")\n.plugin(name: "Plugin")')
            blockers, urls = M.inspect_graph(root, {})
            self.assertEqual(urls, ['https://example.test/dep.git'])
            self.assertTrue(any('Binary SwiftPM' in b for b in blockers))
            self.assertTrue(any('plugin' in b for b in blockers))
            self.assertTrue(any('Missing pinned' in b for b in blockers))


class ArtifactTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.work = Path(self.temporary.name)
        self.bin = self.work / '.build/arm64-apple-ios/release'
        (self.bin / 'Modules').mkdir(parents=True)
        for product in ['ApelinCore', 'ApelinProtocol', 'ApelinToolHost', 'ApelinToolCore', 'ApelinAgentWorker']:
            (self.bin / 'Modules' / (product + '.swiftmodule')).write_bytes(b'fixture module, never compiled')
        for item in SELECTED:
            (self.bin / ('libDevKitCache_' + item['target'] + '.a')).write_bytes(b'!<arch>\nfixture')

    def test_only_explicit_product_archives_are_selected(self):
        (self.bin / 'unrelated.a').write_bytes(b'!<arch>\nother')
        targets, bundles = M.discover_artifacts(self.work, self.bin, SELECTED)
        inputs = [p for item in targets.values() for p in item['linkInputs']]
        self.assertEqual(len(inputs), 2)
        self.assertFalse(any('unrelated' in p for p in inputs))
        files = M.record_files(self.work, targets, bundles)
        self.assertNotIn(str((self.bin / 'unrelated.a').relative_to(self.work)), files)

    def test_missing_real_archive_fails(self):
        (self.bin / 'libDevKitCache_Apelind.a').unlink()
        with self.assertRaisesRegex(M.CacheError, 'missing actual'):
            M.discover_artifacts(self.work, self.bin, SELECTED)

    def test_renamed_non_archive_fails(self):
        (self.bin / 'libDevKitCache_Apelind.a').write_bytes(b'prebuilt executable')
        with self.assertRaisesRegex(M.CacheError, 'not an ar archive'):
            M.discover_artifacts(self.work, self.bin, SELECTED)

    def test_absolute_generated_modulemap_headers_fail(self):
        module = self.bin / 'CDep.build'
        module.mkdir()
        (module / 'module.modulemap').write_text('module CDep { header "/private/source/header.h" }')
        with self.assertRaisesRegex(M.CacheError, 'absolute header'):
            M.discover_artifacts(self.work, self.bin, SELECTED)

    def test_escaping_relative_modulemap_headers_fail(self):
        module = self.bin / 'CDep.build'
        module.mkdir()
        (self.bin / 'elsewhere.h').write_text('header')
        (module / 'module.modulemap').write_text('module CDep { header "../elsewhere.h" }')
        with self.assertRaisesRegex(M.CacheError, 'outside its hashed'):
            M.discover_artifacts(self.work, self.bin, SELECTED)

    def test_cache_schema_is_accepted_by_real_consumer(self):
        targets, bundles = M.discover_artifacts(self.work, self.bin, SELECTED)
        files = M.record_files(self.work, targets, bundles)
        manifest = {'schemaVersion': 1,
            'provenance': {'sourceTreeSha256': 'f' * 64, 'builtFromSource': True, 'builder': 'fixture only'},
            'environment': {'target': 'arm64-apple-ios16.0', 'configuration': 'Release',
                            'sdkTreeSha256': 'a' * 64, 'swiftcSha256': 'b' * 64,
                            'swiftResourceTreeSha256': 'c' * 64, 'swiftVersion': 'fixture'},
            'files': files, 'targets': targets, 'runtimeCopies': bundles}
        path = self.work / 'cache.json'
        path.write_text(json.dumps(manifest))
        checked, resolved = M.D.read_cache(path, 'f' * 64, SELECTED, 'arm64-apple-ios16.0', 'Release')
        self.assertEqual(set(resolved), {'Apelind', 'WorkerAgent'})
        first = self.work / next(iter(files))
        first.write_bytes(b'corrupted')
        with self.assertRaisesRegex(M.D.BuildError, 'hash mismatch'):
            M.D.read_cache(path, 'f' * 64, SELECTED, 'arm64-apple-ios16.0', 'Release')


class SourceHashTests(unittest.TestCase):
    def test_git_metadata_is_excluded_but_source_changes_are_bound(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / '.git').mkdir()
            (root / '.git/config').write_text('one')
            (root / 'Package.swift').write_text('source')
            first = M.source_tree_hash(root)
            (root / '.git/config').write_text('different git metadata')
            self.assertEqual(first, M.source_tree_hash(root))
            (root / '.hidden-source').write_text('new source')
            self.assertNotEqual(first, M.source_tree_hash(root))


if __name__ == '__main__':
    unittest.main()
