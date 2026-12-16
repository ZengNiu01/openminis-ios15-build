"""Host-only fixtures: no SDK, compiler, downloads, signing, or installation."""
import importlib.util
import json
from pathlib import Path
import struct
import tempfile
import unittest
from unittest import mock

DRIVER = Path(__file__).resolve().parents[1] / 'devkit-build.py'
spec = importlib.util.spec_from_file_location('devkit_build', DRIVER)
build = importlib.util.module_from_spec(spec)
spec.loader.exec_module(build)


def dump_pbx(value):
    if isinstance(value, dict):
        return '{' + ''.join(json.dumps(k) + '=' + dump_pbx(v) + ';' for k, v in value.items()) + '}'
    if isinstance(value, list):
        return '(' + ','.join(dump_pbx(item) for item in value) + ')'
    return json.dumps(value)


def fixture_project(root):
    """Actual synchronized-group PBX fixture, with target-specific exclusion."""
    vendor = root / 'DevKit/Apelin'
    project = vendor / 'Apelin.xcodeproj/project.pbxproj'
    project.parent.mkdir(parents=True)
    objects = {
        'project': {'isa': 'PBXProject', 'mainGroup': 'group', 'buildConfigurationList': 'configs'},
        'group': {'isa': 'PBXGroup', 'sourceTree': '<group>', 'children': []},
        'configs': {'isa': 'XCConfigurationList', 'buildConfigurations': ['release', 'debug']},
        'release': {'isa': 'XCBuildConfiguration', 'name': 'Release', 'buildSettings': {'SWIFT_VERSION': '5.0'}},
        'debug': {'isa': 'XCBuildConfiguration', 'name': 'Debug', 'buildSettings': {'SWIFT_VERSION': '5.0'}},
    }
    for index, name in enumerate(build.TARGETS):
        key, group = 'target%d' % index, 'sync%d' % index
        folder = vendor / name
        folder.mkdir()
        (folder / 'main.swift').write_text('print("fixture")\n')
        (folder / 'Excluded.swift').write_text('THIS MUST NOT COMPILE\n')
        (folder / 'README.txt').write_text('not a Swift source')
        objects[key] = {'isa': 'PBXNativeTarget', 'name': name, 'productType': 'com.apple.product-type.tool',
                        'buildConfigurationList': 'configs', 'fileSystemSynchronizedGroups': [group]}
        objects[group] = {'isa': 'PBXFileSystemSynchronizedRootGroup', 'path': name, 'sourceTree': '<group>',
                          'exceptions': ['except%d' % index]}
        objects['except%d' % index] = {'isa': 'PBXFileSystemSynchronizedBuildFileExceptionSet',
                                       'target': key, 'membershipExceptions': ['Excluded.swift']}
        objects['group']['children'].append(group)
    project.write_text(dump_pbx({'rootObject': 'project', 'objects': objects}))
    return vendor


class SourceSelectionTests(unittest.TestCase):
    def test_synchronized_membership_and_exclusions(self):
        with tempfile.TemporaryDirectory() as temporary:
            vendor = fixture_project(Path(temporary))
            selected = build.select_sources(vendor, 'Release')
            self.assertEqual(len(selected), 6)
            for target in selected:
                self.assertEqual(len(target['sources']), 1)
                self.assertTrue(target['sources'][0].endswith('/main.swift'))
            self.assertFalse(any('Apelin/Interface' in p for t in selected for p in t['sources']))

    def test_non_swift_target_source_fails_instead_of_skipping(self):
        with tempfile.TemporaryDirectory() as temporary:
            vendor = fixture_project(Path(temporary))
            (vendor / 'Apelind/native.c').write_text('int main(){}')
            with self.assertRaisesRegex(build.BuildError, 'non-Swift'):
                build.select_sources(vendor, 'Release')

    def test_unreviewed_synchronized_override_fails_closed(self):
        with tempfile.TemporaryDirectory() as temporary:
            vendor = fixture_project(Path(temporary))
            project = vendor / 'Apelin.xcodeproj/project.pbxproj'
            text = project.read_text().replace('"membershipExceptions"=', '"additionalCompilerFlagsByRelativePath"={"main.swift"="-DWHATEVER";};"membershipExceptions"=', 1)
            project.write_text(text)
            with self.assertRaisesRegex(build.BuildError, 'inventory is incomplete'):
                build.select_sources(vendor, 'Release')

    def test_command_source_lists_and_shims(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            vendor = fixture_project(root)
            selected = build.select_sources(vendor, 'Release')
            commands = build.commands(selected, vendor, Path('/device/bin/swiftc'), Path('/sdk'), Path('/resources'), root / 'out', 'Release', 'arm64-apple-ios16.0')
            self.assertEqual(Path(commands[0]['output']).name, 'zengniu-minis-devkitd')
            self.assertIn(str(vendor / 'Shared/XPCShim'), commands[0]['argv'])
            self.assertIn(str(vendor / 'Apelind/Vendor/IrisinExternalClient/CIrisinExternalXPC'), commands[0]['argv'])
            self.assertNotIn('-parse-as-library', commands[0]['argv'])
            self.assertIn('-no_adhoc_codesign', commands[0]['argv'])
            for item in commands:
                self.assertIn(item['sources'][0], item['argv'])
                self.assertNotIn('xcodebuild', item['argv'])


class HashTests(unittest.TestCase):
    def test_tree_hash_tracks_hidden_source_and_content(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / 'file').write_bytes(b'one')
            first = build.tree_sha256(root)
            (root / '.hidden').write_bytes(b'two')
            self.assertNotEqual(first, build.tree_sha256(root))
            (root / '.hidden').unlink()
            self.assertEqual(first, build.tree_sha256(root))
            (root / 'file').write_bytes(b'two')
            self.assertNotEqual(first, build.tree_sha256(root))

    def test_escaping_symlink_rejected(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / 'bad').symlink_to('/etc/passwd')
            with self.assertRaisesRegex(build.BuildError, 'symlink'):
                build.tree_sha256(root)


class CacheTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / 'modules').mkdir()
        (self.root / 'modules/Dep.swiftmodule').write_bytes(b'fixture module only; never executed')
        (self.root / 'libDep.a').write_bytes(b'!<arch>\nfixture')
        self.manifest = {'schemaVersion': 1,
            'provenance': {'sourceTreeSha256': 'f' * 64, 'builtFromSource': True, 'builder': 'fixture test'},
            'environment': {'target': 'arm64-apple-ios16.0', 'configuration': 'Release',
                'sdkTreeSha256': 'a' * 64, 'swiftcSha256': 'b' * 64,
                'swiftResourceTreeSha256': 'c' * 64, 'swiftVersion': 'fixture compiler'},
            'files': {p: build.sha256(self.root / p) for p in ['modules/Dep.swiftmodule', 'libDep.a']},
            'targets': {'Apelind': {'products': ['Dep'], 'moduleSearchPaths': ['modules'], 'linkInputs': ['libDep.a']}}}
        self.path = self.root / 'cache.json'
        self.selected = [{'target': 'Apelind', 'products': ['Dep']}]

    def load(self):
        self.path.write_text(json.dumps(self.manifest))
        return build.read_cache(self.path, 'f' * 64, self.selected, 'arm64-apple-ios16.0', 'Release')

    def test_valid_hashed_cache_resolves_real_link_input(self):
        manifest, resolved = self.load()
        self.assertEqual(resolved['Apelind']['linkInputs'], [str(self.root / 'libDep.a')])

    def test_artifact_hash_mismatch(self):
        (self.root / 'libDep.a').write_bytes(b'corruption')
        with self.assertRaisesRegex(build.BuildError, 'hash mismatch'):
            self.load()

    def test_wrong_vendor_revision_is_rejected(self):
        self.manifest['provenance']['sourceTreeSha256'] = '0' * 64
        with self.assertRaisesRegex(build.BuildError, 'sourceTreeSha256'):
            self.load()

    def test_wrong_target_and_configuration_are_rejected(self):
        self.manifest['environment']['target'] = 'arm64-apple-macosx13.0'
        with self.assertRaisesRegex(build.BuildError, 'target/configuration'):
            self.load()

    def test_unhashed_header_in_include_directory_is_rejected(self):
        (self.root / 'modules/sneaky.h').write_text('unhashed')
        with self.assertRaisesRegex(build.BuildError, 'unhashed file'):
            self.load()

    def test_prebuilt_worker_renamed_as_object_rejected(self):
        worker = self.root / 'worker.o'
        worker.write_bytes(struct.pack('<IIII', 0xfeedfacf, 0x0100000c, 0, 2))
        self.manifest['files']['worker.o'] = build.sha256(worker)
        self.manifest['targets']['Apelind']['linkInputs'] = ['worker.o']
        with self.assertRaisesRegex(build.BuildError, 'MH_OBJECT'):
            self.load()

    def test_changed_product_membership_rejected(self):
        self.manifest['targets']['Apelind']['products'] = ['Other']
        with self.assertRaisesRegex(build.BuildError, 'actual Xcode membership'):
            self.load()

    def test_unknown_compiler_flags_rejected(self):
        self.manifest['targets']['Apelind']['flags'] = ['-load-plugin-executable', '/tmp/evil']
        with self.assertRaisesRegex(build.BuildError, 'unsupported cache target fields'):
            self.load()


if __name__ == '__main__':
    unittest.main()
