"""Real four-target recipe -> prepare -> verify; no synthetic SDK/build readiness."""
from pathlib import Path
import copy
import importlib.util
import json
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('resource_e2e', ROOT / 'tools/minis-resources.py')
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

class EndToEnd(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix='minis-resource-e2e-')
        cls.base = Path(cls.tmp.name)
        cls.recipe = m.make_recipe(ROOT, reviewed_empty_provider=True)
        cls.pin = m.sha(m.recipe_bytes(cls.recipe))
        cls.output = cls.base / 'prepared'
        cls.report = m.prepare(ROOT, cls.recipe, cls.pin, cls.output)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def test_four_targets_context_and_complete_vs_partial(self):
        self.assertEqual({t['target'] for t in self.recipe['targets']},
                         {'Minis', 'MinisShare', 'AgentWidgetExtension', 'MinisFileProvider'})
        driver = m.load_driver(ROOT)
        for t in self.recipe['targets']:
            self.assertEqual(t['contextSha256'], driver.digest(driver.canonical(t['context'])))
            self.assertEqual(t['context']['settings']['IPHONEOS_DEPLOYMENT_TARGET'], '16.0')
        self.assertEqual([r['target'] for r in self.report['compiledResources']], ['AgentWidgetExtension'])
        self.assertEqual([r['target'] for r in self.report['preparedParts']], ['Minis'])
        share = next(t for t in self.recipe['targets'] if t['target'] == 'MinisShare')
        self.assertEqual(share['blockers'], [])
        self.assertEqual(share['compiledInputs'], {})
        import plistlib, hashlib, xml.etree.ElementTree as ET
        info = plistlib.loads((ROOT/'src/ios/ShareExtension/Info.plist').read_bytes())['NSExtension']
        self.assertEqual(info['NSExtensionPrincipalClass'], '$(PRODUCT_MODULE_NAME).ShareViewController')
        self.assertNotIn('NSExtensionMainStoryboard', info)
        storyboard = ET.parse(ROOT/'src/ios/ShareExtension/MainInterface.storyboard')
        self.assertEqual(storyboard.findall('.//connections'), [])
        self.assertEqual(hashlib.sha256((ROOT/'src/ios/ShareExtension/ShareViewController.swift').read_bytes()).hexdigest(), '8539dec42ed9a0924e6fc29cf1341bbc58ef9f6a0e9a13e0d49a746c3a8b8373')
        self.assertFalse(self.report['completeResources'])
        self.assertFalse(self.report['appBuildPerformed'])
        for o in self.report['outputs']:
            self.assertNotIn(Path(o['destination']).suffix, {'.xcassets', '.storyboard', '.xib'})
        self.assertEqual(m.verify(ROOT, self.output, self.pin)['verifiedOutputs'], len(self.report['outputs']))

    def test_complete_fragment_consumed_by_main_driver_resource_phase(self):
        driver = m.load_driver(ROOT)
        project = driver.load_project(ROOT)
        targets = project.inventory('Minis', 'Release')
        cache = driver.Cache.__new__(driver.Cache)
        cache.base = self.output; cache.resources = self.report['compiledResources']
        cache.verified = set(); cache.target_names = {t['name'] for t in targets}
        build = driver.Driver.__new__(driver.Driver)
        build.root = ROOT; build.cache = cache; build.inputs = {}; build.destinations = set(); build.copies = []
        widget = next(t for t in targets if t['name'] == 'AgentWidgetExtension')
        context = next(t['context'] for t in self.recipe['targets'] if t['target'] == widget['name'])
        self.assertEqual(build.resources(widget, context['settings'], self.base / 'Widget.appex', []), {})
        self.assertEqual(len(build.copies), 36)
        # A partial must be merged with actual native compiler products first.
        partial = self.report['preparedParts'][0]
        cache.resources = [{'target': partial['target'], 'inputs': partial['preparedInputs'],
                            'contextSha256': partial['contextSha256'], 'producer': partial['producer'], 'outputs': partial['outputs']}]
        app = next(t for t in targets if t['name'] == 'Minis')
        with self.assertRaisesRegex(ValueError, 'missing raw resource|ALL current source hashes'):
            build.resources(app, next(t['context']['settings'] for t in self.recipe['targets'] if t['target'] == 'Minis'), self.base / 'Minis.app', [])
        # Isolate the compiled phase from known missing rootfs raw inputs:
        # preserve all 25 real compiled inputs, without fabricating source files.
        compiled_app = copy.deepcopy(app)
        compiled_app['resources'] = [dict(e, paths=[p for p in e['paths'] if Path(p).suffix in driver.COMPILED])
                                     for e in app['resources']]
        with self.assertRaisesRegex(ValueError, 'ALL current source hashes'):
            build.resources(compiled_app, next(t['context']['settings'] for t in self.recipe['targets'] if t['target'] == 'Minis'), self.base / 'CompiledOnly.app', [])
        self.assertNotEqual(partial['preparedInputs'], partial['requiredAllInputs'])
        for o in partial['outputs']:
            self.assertTrue(cache.artifact(o).is_file())

    def test_strict_metadata_unknown_and_tampering(self):
        path = self.output / 'output-manifest.json'; original = path.read_bytes()
        changes = [lambda r: r.update(unknown=True),
                   lambda r: r['preparedParts'][0].update(unknown=True),
                   lambda r: r['preparedParts'][0].update(contextSha256='0' * 64),
                   lambda r: r['compiledResources'][0]['producer'].update(id='unreviewed'),
                   lambda r: r['targets'][0].update(status='forged'),
                   lambda r: r['outputs'][0].update(unknown=True)]
        try:
            for change in changes:
                report = copy.deepcopy(self.report); change(report)
                path.write_bytes(m.recipe_bytes(report))
                with self.subTest(change=change), self.assertRaises(ValueError):
                    m.verify(ROOT, self.output, self.pin)
        finally:
            path.write_bytes(original)

    def test_artifact_tamper_and_fragment_unknown_rejected(self):
        path = self.output / self.report['outputs'][0]['path']; raw = path.read_bytes()
        try:
            path.write_bytes(raw + b'tamper')
            with self.assertRaisesRegex(ValueError, 'hash/content'):
                m.verify(ROOT, self.output, self.pin)
        finally:
            path.write_bytes(raw)
        path = self.output / 'cache-fragment.json'; raw = path.read_bytes()
        try:
            obj = json.loads(raw); obj['unknown'] = True; path.write_bytes(m.recipe_bytes(obj))
            with self.assertRaisesRegex(ValueError, 'cache-fragment mismatch'):
                m.verify(ROOT, self.output, self.pin)
        finally:
            path.write_bytes(raw)

    def test_recipe_context_tamper_unknown_and_overwrite_rejected(self):
        for edit in (lambda r: r.update(unknown=True),
                     lambda r: r['targets'][0]['context']['settings'].update(PRODUCT_MODULE_NAME='Forged')):
            recipe = copy.deepcopy(self.recipe); edit(recipe)
            with self.assertRaises(ValueError):
                m.prepare(ROOT, recipe, m.sha(m.recipe_bytes(recipe)), self.base / 'never-created')
            self.assertFalse((self.base / 'never-created').exists())
        before = (self.output / 'output-manifest.json').read_bytes()
        with self.assertRaisesRegex(ValueError, 'output already exists'):
            m.prepare(ROOT, self.recipe, self.pin, self.output)
        self.assertEqual(before, (self.output / 'output-manifest.json').read_bytes())
        with self.assertRaises(ValueError):
            m.new_output(ROOT, ROOT / 'forbidden-resource-output')

    def test_no_provider_config_created_and_default_missing_rejected(self):
        provider = ROOT / 'src/ios/Configs/ProviderCustomization.xcconfig'
        if not provider.exists():
            with self.assertRaisesRegex(ValueError, 'missing resource|missing xcconfig'):
                m.evaluated_contexts(ROOT)
            self.assertFalse(provider.exists())
        inputs = self.recipe['contextEvaluation']['inputs']
        self.assertTrue(inputs)

if __name__ == '__main__':
    unittest.main()
