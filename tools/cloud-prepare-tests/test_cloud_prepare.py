#!/usr/bin/env python3
"""Pure Python fixtures: no fake xcodebuild, no claim of compilation."""
import copy
import importlib.util
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch
import uuid
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('cloud_prepare', ROOT / 'scripts/cloud-prepare.py')
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)
Project = c.load_parser(ROOT)


def fixture_project(directory, names):
    """Randomized IDs/products make hard-coded blueprint IDs fail tests."""
    directory.mkdir(parents=True)
    objects = {}
    def add(record):
        key = uuid.uuid4().hex[:24].upper()
        objects[key] = record
        return key
    configs = []
    for name in ('Debug', 'Release'):
        configs.append(add({'isa': 'XCBuildConfiguration', 'name': name,
                            'buildSettings': {'IPHONEOS_DEPLOYMENT_TARGET': '26.2'}}))
    config = add({'isa': 'XCConfigurationList', 'buildConfigurations': configs})
    ui_package = add({'isa': 'XCLocalSwiftPackageReference', 'relativePath': 'Packages/Runestone'})
    worker_package = add({'isa': 'XCLocalSwiftPackageReference', 'relativePath': 'Packages/ApelinKit'})
    worker_product = add({'isa': 'XCSwiftPackageProductDependency',
                          'package': worker_package, 'productName': 'ApelinCore'})
    targets = []
    for name in names:
        product = add({'isa': 'PBXFileReference', 'path': 'actual-' + name, 'sourceTree': 'BUILT_PRODUCTS_DIR'})
        target = add({'isa': 'PBXNativeTarget', 'name': name,
                      'productReference': product, 'buildConfigurationList': config,
                      'dependencies': [], 'packageProductDependencies': [worker_product]})
        targets.append(target)
    exceptions = []
    if 'Apelin' in names:
        exceptions.append(add({'isa': 'PBXFileSystemSynchronizedBuildFileExceptionSet',
                               'target': targets[names.index('Apelin')], 'membershipExceptions': ['Info.plist']}))
    sync = add({'isa': 'PBXFileSystemSynchronizedRootGroup', 'path': 'Sources',
                'sourceTree': '<group>', 'exceptions': exceptions})
    group = add({'isa': 'PBXGroup', 'children': [sync], 'sourceTree': '<group>'})
    project = add({'isa': 'PBXProject', 'mainGroup': group, 'targets': targets,
                   'buildConfigurationList': config,
                   'packageReferences': [ui_package, worker_package]})
    path = directory / 'project.pbxproj'
    path.write_text(c.dumps_pbx({'objects': objects, 'rootObject': project, 'objectVersion': '77'}))
    return Project(path)


class ProjectTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.project = fixture_project(self.base / 'Engine.xcodeproj', list(c.SERVICES) + ['Apelin'])

    def test_scheme_uses_parsed_random_ids_and_actual_product_paths(self):
        tree = ET.fromstring(c.scheme(self.project, c.SERVICES))
        refs = list(tree.iter('BuildableReference'))
        self.assertEqual([r.get('BlueprintName') for r in refs], list(c.SERVICES))
        for ref in refs:
            name = ref.get('BlueprintName')
            self.assertEqual(ref.get('BlueprintIdentifier'), self.project.targets[name])
            self.assertEqual(ref.get('BuildableName'), 'actual-' + name)
        self.assertNotIn('Apelin', [r.get('BlueprintName') for r in refs])

    def test_prune_reverse_sync_exceptions_and_ui_package_roundtrip(self):
        c.engine_only(self.project)
        c.deployment(self.project, c.SERVICES)
        path = self.project.path
        path.write_text(c.dumps_pbx(self.project.data))
        parsed = Project(path)
        self.assertEqual(set(parsed.targets), set(c.SERVICES))
        self.assertFalse(any(o.get('relativePath') == 'Packages/Runestone' for o in parsed.objects.values()))
        for name in c.SERVICES:
            self.assertEqual(parsed.config(parsed.objects[parsed.targets[name]], 'Release')['buildSettings']['IPHONEOS_DEPLOYMENT_TARGET'], '15.0')
        first = path.read_text()
        c.engine_only(parsed)
        c.deployment(parsed, c.SERVICES)
        self.assertEqual(first, c.dumps_pbx(parsed.data))

    def test_explicit_ios15_deployment_is_applied(self):
        c.deployment(self.project, c.SERVICES, '15.0')
        for name in c.SERVICES:
            self.assertEqual(self.project.config(self.project.objects[self.project.targets[name]], 'Release')['buildSettings']['IPHONEOS_DEPLOYMENT_TARGET'], '15.0')

    def test_unsupported_deployment_is_rejected(self):
        with self.assertRaises(c.PrepareError):
            c.deployment(self.project, c.SERVICES, '14.0')

    def test_missing_target_fails(self):
        del self.project.objects[self.project.targets['WorkerAgent']]
        with self.assertRaisesRegex(c.PrepareError, 'WorkerAgent'):
            c.scheme(self.project, c.SERVICES)

    def test_duplicate_target_fails(self):
        target = self.project.objects[self.project.targets['WorkerAgent']]
        self.project.objects['duplicate'] = copy.deepcopy(target)
        with self.assertRaisesRegex(c.PrepareError, 'exactly one'):
            c.scheme(self.project, c.SERVICES)

    def test_service_cannot_depend_on_ui(self):
        self.project.objects['dep'] = {'isa': 'PBXTargetDependency', 'target': self.project.targets['Apelin']}
        self.project.objects[self.project.targets['WorkerAgent']]['dependencies'] = ['dep']
        with self.assertRaisesRegex(c.PrepareError, 'leaves engine-only'):
            c.engine_only(self.project)

    def test_serializer_escapes_openstep_strings(self):
        value = {'url': 'https://github.com/a/b', 'flags': '$(inherited) "hello"',
                 'slash': 'a\\b', 'items': ['YES', 'x;y', 'a\nb']}
        spec = importlib.util.spec_from_file_location('parser_test', ROOT / 'tools/apelin-preflight.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        self.assertEqual(module.parse_pbx(c.dumps_pbx(value)), value)


class PrepareTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.root = self.base / 'copy'
        # Small complete fixture assembled from real source manifests and lock
        # evidence; never copy binaries or the huge vendored source forest.
        files = ['tools/apelin-preflight.py', c.ENGINE + '/project.pbxproj',
                 c.APP + '/project.pbxproj',
                 c.APP + '/xcshareddata/xcschemes/Minis.xcscheme',
                 'src/ios/Configs/ProviderCustomization.xcconfig.example',
                 'deps/agent-swift59/supplemental-pins.json',
                 'deps/main-swift/Package.resolved.candidate.json']
        for name in ('ApelinKit', 'ApelinFormats', 'ApelinDiagnostics', 'ApelinAgent'):
            files += [c.PACKAGES + '/' + name + '/Package.swift',
                      c.PACKAGES + '/' + name + '/Package.resolved']
        for rel in files:
            src, dst = ROOT / rel, self.root / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(src, dst)
        self.output = self.base / 'evidence/prepare-report.json'

    def test_plan_no_source_mutations_and_real_constraints(self):
        before = {p: p.read_bytes() for p in self.root.rglob('*') if p.is_file()}
        report = c.prepare(self.root, self.output, plan_only=True)
        self.assertEqual(report['status'], 'planned-unverified')
        self.assertFalse(report['resolverExecuted'])
        self.assertEqual(report['minimumSwift'], '6.1')
        self.assertEqual(before, {p: p.read_bytes() for p in before})
        pins = {p['identity']: p for p in report['candidate']['pins']}
        self.assertEqual(pins['swift-collections']['state'], {
            'version': '1.1.4', 'revision': '671108c96644956dddcd89dd59c203dcdb36cec7'})
        review = report['selectionReview']['swift-collections']
        self.assertEqual(review['delivered']['state']['version'], '1.7.3')
        self.assertEqual(review['selected'], pins['swift-collections'])
        self.assertIn('Deque', review['reason'])
        self.assertEqual(pins['libarchive.xcframework']['state']['version'], '1.0.1')
        self.assertEqual(pins['swift-nio']['state']['version'], '2.103.0')
        self.assertIn('swift-certificates', pins)

    def test_apply_idempotence_preserves_scheme_and_no_fake_resolved(self):
        scheme_path = self.root / c.APP / 'xcshareddata/xcschemes/Minis.xcscheme'
        original_scheme = scheme_path.read_bytes()
        locks = {p: p.read_bytes() for p in self.root.rglob('Package.resolved')}
        with patch.object(c, 'toolchain', return_value={'fixture': 'no compiler invoked'}):
            c.prepare(self.root, self.output)
            first = {p: p.read_bytes() for p in self.root.rglob('*') if p.is_file()}
            c.prepare(self.root, self.output)
        self.assertEqual(first, {p: p.read_bytes() for p in first})
        self.assertFalse(list(self.root.rglob('Package.resolved')))
        for path, data in locks.items():
            backup = self.output.parent / 'provenance/input-locks' / path.relative_to(self.root)
            self.assertEqual(backup.read_bytes(), data)
        self.assertEqual(original_scheme, scheme_path.read_bytes())
        engine = Project(self.root / c.ENGINE / 'project.pbxproj')
        self.assertEqual(set(engine.targets), set(c.SERVICES))
        self.assertFalse(any(o.get('relativePath') == 'Packages/Runestone' for o in engine.objects.values()))
        for name in ('ApelinKit', 'ApelinFormats', 'ApelinDiagnostics', 'ApelinAgent'):
            text = (self.root / c.PACKAGES / name / 'Package.swift').read_text()
            self.assertNotIn('deps/local-swift59', text)
        diag = (self.root / c.PACKAGES / 'ApelinDiagnostics/Package.swift').read_text()
        for name in ('IcliKit', 'IcliLaunch', 'IcliSystem'):
            self.assertIn('.product(name: "' + name + '"', diag)
        self.assertTrue((self.root / 'src/ios/Configs/ProviderCustomization.xcconfig').is_file())

    def test_toolchain_failure_records_evidence_without_mutation(self):
        before = (self.root / c.ENGINE / 'project.pbxproj').read_bytes()
        with patch.object(c, 'toolchain', side_effect=c.PrepareError('requires Swift >=6.4')):
            with self.assertRaisesRegex(c.PrepareError, '6.4'):
                c.prepare(self.root, self.output)
        report = json.loads(self.output.read_text())
        self.assertEqual(report['status'], 'failed')
        self.assertIn('6.4', report['error'])
        self.assertEqual(before, (self.root / c.ENGINE / 'project.pbxproj').read_bytes())

    def test_provider_user_values_never_overwritten(self):
        provider = self.root / 'src/ios/Configs/ProviderCustomization.xcconfig'
        provider.write_text('CUSTOM_VALUE = fixture-value\n')
        with patch.object(c, 'toolchain', return_value={}):
            c.prepare(self.root, self.output)
        self.assertEqual(provider.read_text(), 'CUSTOM_VALUE = fixture-value\n')

    def test_version_specific_manifest_cannot_override_cloud_constraints(self):
        variant = self.root / c.PACKAGES / 'ApelinAgent/Package@swift-6.1.swift'
        variant.write_text('// fixture override')
        with self.assertRaisesRegex(c.PrepareError, 'would override cloud constraints'):
            c.prepare(self.root, self.output, plan_only=True)

    def test_modern_dependency_drift_fails_closed(self):
        p = self.root / c.PACKAGES / 'ApelinAgent/Package.resolved'
        lock = json.loads(p.read_text())
        for pin in lock['pins']:
            if pin['identity'] == 'swift-collections':
                pin['state']['version'] = '1.1.4'
        p.write_text(json.dumps(lock))
        with self.assertRaisesRegex(c.PrepareError, 're-evaluate toolchain'):
            c.prepare(self.root, self.output, plan_only=True)


if __name__ == '__main__':
    unittest.main()
