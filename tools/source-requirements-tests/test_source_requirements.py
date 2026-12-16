#!/usr/bin/env python3
"""Literal graph unit tests plus restored-project integration tests; no Swift."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('source_requirements', ROOT / 'tools/devkit-source-requirements.py')
S = importlib.util.module_from_spec(spec)
spec.loader.exec_module(S)


def package(path, name='P', tools='5.9', dependencies='', targets=None, modes=''):
    path.mkdir(parents=True, exist_ok=True)
    text = '''// swift-tools-version: %s
import PackageDescription
let package = Package(name: "%s",
    products: [.library(name: "P", targets: ["P"])],
    dependencies: [%s], targets: [%s]%s)
''' % (tools, name, dependencies, targets or '.target(name: "P")', modes)
    (path / 'Package.swift').write_text(text)
    return path


class LiteralGraphTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def inventory(self, directory):
        graph = S.Inventory()
        graph.product(directory, 'P', ['fixture'])
        graph.declarations_from(directory)
        return graph

    def test_unrelated_package_never_loaded(self):
        main = package(self.root / 'P')
        unrelated = package(self.root / 'Unused', tools='99.0')
        # Even an unsupported manifest in a sibling must not poison this scope.
        (unrelated / 'Package.swift').write_text('// swift-tools-version: 99.0\nfatalError("unused")')
        graph = self.inventory(main)
        self.assertEqual(set(graph.packages), {str(main)})
        self.assertFalse(graph.blockers)

    def test_reachable_local_product_included(self):
        package(self.root / 'Q', name='Q', tools='6.1')
        main = package(self.root / 'P', dependencies='.package(path: "../Q")',
                       targets='.target(name: "P", dependencies: [.product(name: "P", package: "Q")])')
        graph = self.inventory(main)
        self.assertEqual({x['package'] for x in graph.selected.values()}, {'P', 'Q'})
        self.assertFalse(graph.blockers)

    def test_missing_local_package_blocks(self):
        main = package(self.root / 'P', dependencies='.package(path: "../Missing")',
                       targets='.target(name: "P", dependencies: [.product(name: "P", package: "Missing")])')
        graph = self.inventory(main)
        self.assertIn('manifest-unavailable-or-unsupported', {x['code'] for x in graph.blockers})

    def test_missing_selected_product_blocks(self):
        main = package(self.root / 'P')
        graph = S.Inventory()
        graph.product(main, 'Absent', ['fixture'])
        self.assertEqual(graph.blockers[0]['code'], 'missing-product')

    def test_missing_selected_target_blocks(self):
        main = package(self.root / 'P', targets='.target(name: "Other")')
        graph = self.inventory(main)
        self.assertIn('missing-target', {x['code'] for x in graph.blockers})

    def test_tools_metadata_not_source_language_requirement(self):
        main = package(self.root / 'P', tools='6.1', modes=', swiftLanguageModes: [.v5]')
        graph = self.inventory(main)
        self.assertEqual(graph.packages[str(main)]['toolsVersion'], '6.1')
        self.assertEqual(graph.selected[str(main) + ':P']['languageModes'], ['5'])

    def test_target_language_override(self):
        main = package(self.root / 'P', tools='6.0',
                       targets='.target(name: "P", swiftSettings: [.swiftLanguageMode(.v5)])')
        graph = self.inventory(main)
        self.assertEqual(graph.selected[str(main) + ':P']['languageModes'], ['5'])
        self.assertFalse(graph.blockers)

    def test_unselected_test_and_binary_not_compiled(self):
        main = package(self.root / 'P', targets='''.target(name: "P"),
            .testTarget(name: "Tests", dependencies: ["Binary"]),
            .binaryTarget(name: "Binary", path: "Absent.xcframework")''')
        graph = self.inventory(main)
        self.assertEqual({x['target'] for x in graph.selected.values()}, {'P'})
        self.assertFalse(graph.blockers)

    def test_selected_binary_blocks(self):
        main = package(self.root / 'P', targets='''.target(name: "P", dependencies: ["B"]),
            .binaryTarget(name: "B", path: "B.xcframework")''')
        graph = self.inventory(main)
        self.assertIn('unsupported-selected-target', {x['code'] for x in graph.blockers})

    def test_remote_product_unresolved_is_visible(self):
        main = package(self.root / 'P', dependencies='.package(url: "https://example.invalid/Q.git", from: "1.0.0")',
                       targets='.target(name: "P", dependencies: [.product(name: "Q", package: "Q")])')
        graph = self.inventory(main)
        edge = next(x for x in graph.unresolved if x['role'] == 'compile-required')
        self.assertEqual(edge['product'], 'Q')
        self.assertEqual(edge['dependency']['location'], 'https://example.invalid/Q.git')

    def test_local_catalog_traversed_without_execution(self):
        remote = package(self.root / 'Q', name='Q')
        main = package(self.root / 'P', dependencies='.package(url: "https://example.invalid/Q", from: "1.0.0")',
                       targets='.target(name: "P", dependencies: [.product(name: "P", package: "Q")])')
        with patch('subprocess.run', side_effect=AssertionError('must never execute')):
            graph = S.Inventory({'https://example.invalid/Q': str(remote)})
            graph.product(main, 'P', ['fixture'])
            graph.declarations_from(main)
        self.assertFalse(graph.blockers)
        self.assertEqual(len(graph.selected), 2)

    def test_computed_graph_fails_closed(self):
        main = package(self.root / 'P', targets='.target(name: "P")')
        text = (main / 'Package.swift').read_text().replace('targets: [.target(name: "P")]', 'targets: computedTargets')
        (main / 'Package.swift').write_text(text)
        self.assertTrue(self.inventory(main).blockers)

    def test_comments_do_not_create_edges(self):
        main = package(self.root / 'P')
        text = (main / 'Package.swift').read_text().replace('dependencies: []',
            'dependencies: [/* nested /* .package(path: "../Missing") */ comment */]')
        (main / 'Package.swift').write_text(text)
        self.assertFalse(self.inventory(main).blockers)

    def test_condition_uses_ios_and_exposes_manifest_envelope(self):
        main = package(self.root / 'P', dependencies='.package(url: "https://example.invalid/Q", from: "1.0.0")',
            targets='''.target(name: "P", dependencies: [
                .product(name: "Q", package: "Q", condition: .when(platforms: [.macOS]))])''')
        graph = self.inventory(main)
        self.assertEqual({x['role'] for x in graph.unresolved}, {'manifest-declaration-envelope'})

    def test_manifest_variant_blocks_unproven_selection(self):
        main = package(self.root / 'P')
        (main / 'Package@swift-6.0.swift').write_text('// unknown variant')
        self.assertIn('manifest-variant-unselected', {x['code'] for x in self.inventory(main).blockers})

    def test_cycle_blocks(self):
        main = package(self.root / 'P', targets='''.target(name: "P", dependencies: ["Q"]),
            .target(name: "Q", dependencies: ["P"])''')
        self.assertIn('target-dependency-cycle', {x['code'] for x in self.inventory(main).blockers})

    def test_plugin_and_opaque_compiler_options_block(self):
        main = package(self.root / 'P', targets='''.target(name: "P", plugins: [.plugin(name: "Generator")],
            swiftSettings: customSettings)''')
        codes = {x['code'] for x in self.inventory(main).blockers}
        self.assertTrue({'selected-build-plugin', 'opaque-compiler-settings'} <= codes)


class ReportTests(unittest.TestCase):
    def test_language_options_are_alternatives_not_highest_requirement(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            main = package(root / 'P', tools='6.1', modes=', swiftLanguageModes: [.v5, .v6]')
            native = [dict(buildTarget='mainapp', nativeTarget='Minis', project='fixture',
                           languageMode='5', products=[dict(product='P', packagePath=str(main))])]
            with patch.object(S, 'roots_for', return_value=native):
                data = S.report(root, ['mainapp'])
            self.assertEqual(data['minimumToolsVersion'], '6.1')
            self.assertEqual(data['requirements']['languageModeCompilerLowerBound'], '5')
            self.assertIsNone(data['requirements']['sourceSyntaxMinimumCompilerVersion'])
            self.assertFalse(data['semanticCompilationVerified'])

    def test_mainapp_excludes_agent_and_runestone_from_compilation(self):
        data = S.report(ROOT, ['mainapp'])
        self.assertEqual({p['name'] for p in data['requiredPackages']}, {'ApelinKit'})
        self.assertEqual(data['requiredPackages'][0]['selectedTargets'], ['ApelinCore', 'ApelinProtocol'])
        self.assertEqual(data['minimumToolsVersion'], '5.9')
        self.assertEqual(data['requirements']['declarationEnvelopeToolsVersionLowerBound'], '5.9')
        self.assertTrue({'ApelinAgent', 'Runestone'} <= {p['name'] for p in data['unusedPackages']})
        self.assertTrue(data['unresolvedExternalDependencies'])
        self.assertFalse(data['minimumToolsVersionComplete'])

    def test_all_scope_keeps_real_agent_kwwk_blocker(self):
        data = S.describe(ROOT)
        agent = next(p for p in data['requiredPackages'] if p['name'] == 'ApelinAgent')
        self.assertEqual(agent['minimumToolsVersion'], '6.1')
        self.assertEqual(agent['selectedTargets'], ['ApelinAgent', 'ApelinAgentWorker'])
        self.assertEqual(data['minimumToolsVersion'], '6.1')
        self.assertEqual({p['name'] for p in data['unusedPackages']}, {'Runestone'})
        products = {x['product'] for x in data['unresolvedExternalDependencies']
                    if x['url'] == 'https://github.com/yellowplushq/kwwk.git' and x['role'] == 'compile-required'}
        self.assertEqual(products, {'KWWKAgent', 'KWWKMCP', 'KWWKAI'})
        self.assertFalse(data['buildReady'])
        self.assertFalse(data['compilerExecuted'])

    def test_worker_build_does_not_reach_agent(self):
        data = S.report(ROOT, ['WorkerBuild'])
        self.assertEqual({p['name'] for p in data['requiredPackages']}, {'ApelinKit', 'ApelinFormats'})
        self.assertEqual(data['minimumToolsVersion'], '5.9')
        self.assertIn('ApelinAgent', {p['name'] for p in data['unusedPackages']})

    def test_roots_match_existing_build_consumers_without_importing_them(self):
        import ast
        def constant(path, name):
            for node in ast.parse(path.read_text()).body:
                if isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == name for t in node.targets):
                    return ast.literal_eval(node.value)
            self.fail('missing consumer constant: ' + name)
        targets = constant(ROOT / 'tools/devkit-build.py', 'TARGETS')
        mapping = constant(ROOT / 'tools/devkit-cache-build.py', 'PRODUCT_PACKAGE')
        self.assertEqual(set(targets), set(S.DEVKIT_TARGETS))
        data = S.report(ROOT, list(S.DEVKIT_TARGETS))
        expected = {
            'Apelind': ['ApelinCore', 'ApelinProtocol', 'ApelinToolHost', 'ApelinToolCore'],
            'WorkerEnvironment': ['ApelinCore', 'ApelinProtocol', 'ApelinEnvironment', 'ApelinGit'],
            'WorkerBuild': ['ApelinCore', 'ApelinProtocol', 'ApelinProject', 'ApelinBuild'],
            'WorkerAgent': ['ApelinCore', 'ApelinProtocol', 'ApelinProject', 'ApelinAgentWorker'],
            'WorkerDiagnostics': ['ApelinCore', 'ApelinProtocol', 'ApelinDiagnosticsWorker'],
            'WorkerLogReader': ['ApelinCore', 'ApelinProtocol', 'ApelinLogReaderWorker'],
        }
        for row in data['nativeTargets']:
            self.assertEqual([p['product'] for p in row['products']], expected[row['buildTarget']])
            for item in row['products']:
                self.assertEqual(Path(item['packagePath']).name, mapping[item['product']])

    def test_invalid_native_root_is_blocked_not_an_empty_success(self):
        with tempfile.TemporaryDirectory() as directory:
            data = S.report(Path(directory))
        self.assertFalse(data['minimumToolsVersionComplete'])
        self.assertEqual(data['blockers'][0]['code'], 'native-graph-unavailable')

    def test_api_and_cli_emit_same_contract(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / 'report.json'
            with patch('builtins.print'):
                code = S.main(['--root', str(ROOT), '--build-target', 'WorkerAgent', '--output', str(output)])
            data = json.loads(output.read_text())
        self.assertEqual(code, 2)
        self.assertEqual(data['buildTargets'], ['WorkerAgent'])
        self.assertEqual(data['minimumToolsVersion'], '6.1')
        self.assertTrue(data['unresolvedExternalDependencies'])


if __name__ == '__main__':
    unittest.main()
