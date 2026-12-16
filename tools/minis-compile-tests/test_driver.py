"""Portable validation only: synthetic dependency bytes, no compiler invocation."""
import contextlib
import copy
import importlib.util
import io
import json
from pathlib import Path
import plistlib
import shutil
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location('minis_compile', ROOT / 'tools/minis-compile.py')
d = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(d)


def macho_fixture(kind=1, platform=2):
    return struct.pack('<8I', 0xfeedfacf, 0x100000c, 0, kind, 1, 24, 0, 0) + struct.pack('<6I', 0x32, 24, platform, 16 << 16, 0, 0)


def archive_fixture(name='dependency.o', platform=2):
    data = macho_fixture(platform=platform)
    header = (name + '/').ljust(16) + '0'.ljust(12) + '0'.ljust(6) + '0'.ljust(6) + '100644'.ljust(8) + str(len(data)).ljust(10) + '`\n'
    return b'!<arch>\n' + header.encode() + data + (b'\n' if len(data) % 2 else b'')


class FixtureProject:
    def __init__(self, root, scripts):
        self.base = root / 'src/ios'
        self.path = self.base / 'Minis.xcodeproj/project.pbxproj'
        self.path.parent.mkdir(parents=True)
        self.path.write_text('fixture project bytes; no compiler\n')
        self.project = {'owner': 'project'}
        self.objects = {}
        self.issues = []
        self.common = {'SDKROOT': 'iphoneos', 'SWIFT_COMPILATION_MODE': 'wholemodule',
                       'SWIFT_VERSION': '5.0', 'CURRENT_PROJECT_VERSION': '1', 'MARKETING_VERSION': '1.15',
                       'TARGETED_DEVICE_FAMILY': '1,2', 'IPHONEOS_DEPLOYMENT_TARGET': '16.0',
                       'CLANG_ENABLE_OBJC_ARC': 'YES', 'CLANG_ENABLE_OBJC_WEAK': 'YES',
                       'CLANG_ENABLE_MODULES': 'YES', 'GCC_C_LANGUAGE_STANDARD': 'gnu17',
                       'CLANG_CXX_LANGUAGE_STANDARD': 'gnu++20',
                       'GCC_PREPROCESSOR_DEFINITIONS': ['ISH_INTERNAL=1', 'GUEST_ARM64=1']}
        self.records = []
        for name in ('MinisShare', 'AgentWidgetExtension', 'MinisFileProvider', 'Minis'):
            source = self.base / name / (name + 'Entry.swift')
            source.parent.mkdir(parents=True)
            source.write_text('import Foundation\n')
            plist = source.parent / 'Info.plist'
            plist.write_bytes(plistlib.dumps({'NSExtension': {'NSExtensionPrincipalClass': '$(PRODUCT_MODULE_NAME).Entry'}}))
            settings = {'PRODUCT_NAME': '$(TARGET_NAME)', 'PRODUCT_BUNDLE_IDENTIFIER': 'com.fixture.' + name,
                        'INFOPLIST_FILE': str(plist)}
            self.objects[name] = {'owner': name, 'settings': settings}
            record = {'id': name, 'name': name, 'settings': settings, 'sources': [{'paths': [str(source)], 'settings': {}}],
                      'resources': [], 'headers': [], 'frameworks': [], 'packages': [], 'scripts': [], 'copies': []}
            self.records.append(record)
        main = self.records[-1]
        main['scripts'] = scripts
        main['settings'].update({'OTHER_LDFLAGS': ['-lish', '-force_load', str(root / 'deps/libs/libish_aot.a')],
                                 'SWIFT_OBJC_BRIDGING_HEADER': str(self.base / 'Original-Bridging.h'),
                                 'SWIFT_ACTIVE_COMPILATION_CONDITIONS': 'DEVICE_FIXTURE'})
        (self.base / 'Original-Bridging.h').write_text('#include <Foundation/Foundation.h>\n')
        for filename in ('ProviderCustomizationGenerated.swift', 'DebugSkillGenerated.swift'):
            main['sources'].append({'paths': [str(self.base / 'Generated' / filename)], 'settings': {}})
        for filename in ('NativeObjc.m', 'NativeC.c', 'NativeCxx.mm'):
            p = self.base / 'Minis' / filename
            p.write_text('/* source fixture */\n')
            main['sources'].append({'paths': [str(p)], 'settings': {}})
        tests = self.base / 'Tests/DoNotCompile.swift'
        tests.parent.mkdir(); tests.write_text('DO NOT COMPILE\n')

    def inventory(self, root, configuration):
        assert (root, configuration) == ('Minis', 'Release')
        return copy.deepcopy(self.records)

    def config(self, owner, configuration):
        return {'buildSettings': self.common if owner['owner'] == 'project' else owner['settings']}


class DriverTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.tmp = Path(self.temp.name)
        self.root = self.tmp / 'source'
        (self.root / 'tools').mkdir(parents=True)
        shutil.copy(ROOT / 'tools/minis-compile.py', self.root / 'tools/minis-compile.py')
        shutil.copy(ROOT / 'tools/apelin-preflight.py', self.root / 'tools/apelin-preflight.py')
        original = d.load_project(ROOT)
        scripts = original.inventory('Minis', 'Release')[-1]['scripts']
        self.project = FixtureProject(self.root, scripts)
        (self.root / 'scripts').mkdir()
        shutil.copy(ROOT / 'scripts/gen_debug_skill.sh', self.root / 'scripts/gen_debug_skill.sh')
        self.sdk = self.tmp / 'sdk'
        self.sdk.mkdir(); (self.sdk / 'SDKSettings.plist').write_bytes(plistlib.dumps({'fixture': True}))
        self.cache = self.tmp / 'cache'
        self.cache.mkdir()
        self.manifest = self.cache / 'cache.json'
        self.tool = Path(sys.executable).resolve()
        self.data = {'schemaVersion': 1, 'configuration': 'Release', 'platform': 'iphoneos', 'architecture': 'arm64',
                     'projectSha256': d.tree_hash(self.project.path), 'sdkSettingsSha256': d.tree_hash(self.sdk / 'SDKSettings.plist'),
                     'toolchain': {x + 'Sha256': d.tree_hash(self.tool) for x in ('swiftc', 'clang', 'clangxx')},
                     'modules': [], 'compiledResources': []}
        dep = self.root / 'deps/ish'
        dep.mkdir(parents=True); (dep / 'dependency.c').write_text('/* dependency */\n')
        recipe = self.root / 'deps/build_ish.sh'; recipe.write_text('# fixture reviewed recipe\n')
        includes = self.cache / 'include'; includes.mkdir(); (includes / 'dependency.h').write_text('/* dependency header */\n')
        producer = {'argv': ['fixture-build', '-target', 'arm64-apple-ios16.0']}
        module = {'id': 'ish', 'kind': 'native', 'provides': ['library:ish', 'native:deps/libs/libish_aot.a'],
                  'sourceRoots': [{'path': 'deps/ish', 'sha256': d.tree_hash(dep)}],
                  'inputs': [{'path': 'deps/build_ish.sh', 'sha256': d.tree_hash(recipe)}],
                  'producer': producer, 'recipeSha256': d.digest(d.canonical(producer)),
                  'includePaths': [self.artifact(includes)], 'linkInputs': []}
        for filename in ('libish.a', 'libish_aot.a'):
            path = self.cache / filename; path.write_bytes(archive_fixture())
            module['linkInputs'].append(dict(self.artifact(path), kind='archive'))
        self.data['modules'].append(module)
        self.add_package()
        self.add_storyboard()
        self.save()

    def artifact(self, path, **extra):
        return dict(path=path.relative_to(self.cache).as_posix(), sha256=d.tree_hash(path), **extra)

    def save(self):
        self.manifest.write_text(json.dumps(self.data, indent=2))
        self.args = d.arguments(['--root', str(self.root), '--sdk', str(self.sdk),
                                 '--swiftc', str(self.tool), '--clang', str(self.tool), '--clangxx', str(self.tool),
                                 '--cache', str(self.manifest), '--cache-sha256', d.tree_hash(self.manifest),
                                 '--output', str(self.tmp / 'new-output'), '--report', str(self.tmp / 'report.json'), '--plan'])

    def driver(self):
        with patch.object(d, 'load_project', return_value=self.project):
            return d.Driver(self.args)

    def add_package(self):
        package = self.root / 'DevKit/Package'
        package.mkdir(parents=True, exist_ok=True); (package / 'Package.swift').write_text('// fixture\n')
        (package / 'Dependency.swift').write_text('public struct Dependency {}\n')
        ref = {'isa': 'XCLocalSwiftPackageReference', 'relativePath': '../../DevKit/Package'}
        self.project.records[-1]['packages'] = [{'product': 'FixturePackage', 'package': ref}]
        archive = self.cache / 'libFixturePackage.a'; archive.write_bytes(archive_fixture('package.o'))
        self.data['modules'].append({'id': 'package', 'kind': 'package', 'provides': ['package:FixturePackage'],
            'sourceRoots': [{'path': 'DevKit/Package', 'sha256': d.tree_hash(package)}],
            'inputs': [{'path': 'DevKit/Package/Package.swift', 'sha256': d.tree_hash(package / 'Package.swift')}],
            'package': {'referenceSha256': d.digest(d.canonical(ref)), 'revision': 'a' * 40},
            'linkInputs': [dict(self.artifact(archive), kind='archive')]})

    def add_storyboard(self):
        target = self.project.records[0]
        path = self.project.base / 'MinisShare/Interface.storyboard'; path.write_text('<document/>\n')
        target['resources'].append({'paths': [str(path)], 'settings': {}})
        compiled = self.cache / 'Interface.storyboardc'; compiled.mkdir(); (compiled / 'fixture.nib').write_bytes(b'fixture resource')
        settings = d.evaluated_settings(self.project, target, 'Release', self.sdk)
        self.data['compiledResources'].append({'target': target['name'], 'producer': {'tool': 'fixture-only'},
            'inputs': {path.relative_to(self.root).as_posix(): d.tree_hash(path)},
            'contextSha256': d.digest(d.canonical(d.resource_context(target, settings))),
            'outputs': [self.artifact(compiled, destination='Interface.storyboardc')]})

    def test_real_project_membership(self):
        project = d.load_project(ROOT)
        targets = project.inventory('Minis', 'Release')
        self.assertEqual([t['name'] for t in targets], ['MinisShare', 'AgentWidgetExtension', 'MinisFileProvider', 'Minis'])
        sources = [p for t in targets for entry in t['sources'] for p in entry['paths']]
        self.assertTrue(any(p.endswith('DevelopmentInputScope.c') for p in sources))
        self.assertTrue(any(p.endswith('DevelopmentSessionInput.swift') for p in sources))
        self.assertFalse(any('/Tests/' in p or '/MinisTests/' in p for p in sources))

    def test_real_project_release_settings_without_writing_user_config(self):
        project = d.load_project(ROOT)
        for target in project.inventory('Minis', 'Release'):
            # Only the untracked local customization is supplied as an empty fixture.
            with patch.object(d, 'xcconfig', return_value={'ANTHROPIC_OAUTH_IDENTIFIER_PROMPT': ''}):
                settings = d.evaluated_settings(project, target, 'Release', self.sdk)
            self.assertEqual(settings['SDKROOT'], str(self.sdk))
            self.assertEqual(settings['PRODUCT_NAME'], 'ZengniuMinis' if target['name'] == 'Minis' else target['name'])
            if target['name'] == 'Minis':
                self.assertEqual(settings['PRODUCT_MODULE_NAME'], 'Minis')
                self.assertEqual(settings['PRODUCT_BUNDLE_IDENTIFIER'], 'com.zengniu.minis.app')
            self.assertEqual(settings['GCC_PREPROCESSOR_DEFINITIONS'], ['ISH_INTERNAL=1', 'GUEST_ARM64=1', ''])
            if target['name'] == 'Minis':
                self.assertIn('deps/libs/libish_aot.a', ' '.join(settings['OTHER_LDFLAGS']))

    def test_plan_actual_argv_membership_and_order(self):
        driver = self.driver(); plan = driver.plan()
        self.assertFalse(plan['built']); self.assertFalse(driver.output.exists())
        swift = [c for c in plan['commands'] if c['phase'].endswith(':swift')]
        self.assertEqual(len(swift), 4)
        phases = [c['phase'] for c in plan['commands']]
        self.assertLess(phases.index('Minis:swift'), phases.index('Minis:clang'))
        main = swift[-1]['argv']
        for flag in ('-parse-as-library', '-whole-module-optimization', '-emit-object', '-emit-objc-header', '-import-objc-header'):
            self.assertIn(flag, main)
        self.assertIn(str(self.project.base / 'Original-Bridging.h'), main)
        self.assertIn('DEVICE_FIXTURE', main)
        all_argv = '\n'.join(' '.join(c['argv']) for c in plan['commands'])
        self.assertNotIn('DoNotCompile.swift', all_argv)
        self.assertNotIn('xcodebuild', all_argv); self.assertNotIn('xcrun', all_argv)
        objc = next(c['argv'] for c in plan['commands'] if 'NativeObjc.m' in ' '.join(c['argv']))
        c = next(c['argv'] for c in plan['commands'] if 'NativeC.c' in ' '.join(c['argv']))
        cxx = next(c['argv'] for c in plan['commands'] if 'NativeCxx.mm' in ' '.join(c['argv']))
        self.assertIn('-fobjc-arc', objc); self.assertNotIn('-fobjc-arc', c)
        self.assertIn('-std=gnu++20', cxx); self.assertIn('-fobjc-arc', cxx)
        link = next(c['argv'] for c in plan['commands'] if c['phase'] == 'Minis:link')
        self.assertIn('-force_load', link); self.assertIn(str(self.cache / 'libish_aot.a'), link)

    def test_generated_release_sources_and_concrete_plist(self):
        with patch.dict('os.environ', {'ANTHROPIC_OAUTH_IDENTIFIER_PROMPT': 'quote" slash\\ newline\n'}):
            driver = self.driver()
        writes = {p.name: data for p, data in driver.writes}
        generated = writes['ProviderCustomizationGenerated.swift'].decode()
        self.assertIn('quote\\" slash\\\\ newline\\u{a}', generated)
        self.assertIn(b'#if DEBUG\nenum DebugSkillGenerated', writes['DebugSkillGenerated.swift'])
        self.assertIn(b'skillMarkdownB64 = ""', writes['DebugSkillGenerated.swift'])
        info = plistlib.loads(writes['Info.plist'])
        self.assertEqual(info['CFBundleIdentifier'], 'com.fixture.Minis')
        self.assertEqual(info['CFBundleExecutable'], 'Minis')
        self.assertNotIn('$(', str(info))

    def test_manifest_sdk_source_resource_hash_binding(self):
        self.manifest.write_text(self.manifest.read_text() + ' ')
        with self.assertRaisesRegex(d.BuildError, 'sha256 mismatch'): self.driver()
        self.save(); (self.sdk / 'SDKSettings.plist').write_bytes(b'changed')
        with self.assertRaisesRegex(d.BuildError, 'sha256 mismatch'): self.driver()
        (self.sdk / 'SDKSettings.plist').write_bytes(plistlib.dumps({'fixture': True}))
        source = self.project.base / 'MinisShare/Interface.storyboard'; source.write_text('changed')
        with self.assertRaisesRegex(d.BuildError, 'ALL current source hashes'): self.driver()

    def test_resource_output_and_context_rejection(self):
        (self.cache / 'Interface.storyboardc/fixture.nib').write_bytes(b'changed')
        with self.assertRaisesRegex(d.BuildError, 'sha256 mismatch'): self.driver()
        (self.cache / 'Interface.storyboardc/fixture.nib').write_bytes(b'fixture resource')
        self.data['compiledResources'][0]['contextSha256'] = '0' * 64; self.save()
        with self.assertRaisesRegex(d.BuildError, 'target/settings mismatch'): self.driver()

    def test_disguised_app_object_and_executable_rejected(self):
        path = self.cache / 'libish.a'; path.write_bytes(archive_fixture('NativeObjc.o'))
        self.data['modules'][0]['linkInputs'][0]['sha256'] = d.tree_hash(path); self.save()
        with self.assertRaisesRegex(d.BuildError, 'app source object forbidden'): self.driver()
        path.write_bytes(macho_fixture(kind=2))
        self.data['modules'][0]['linkInputs'][0]['sha256'] = d.tree_hash(path); self.save()
        with self.assertRaisesRegex(d.BuildError, 'dependency dylibs'): self.driver()

    def test_simulator_cache_rejected(self):
        path = self.cache / 'libish.a'; path.write_bytes(archive_fixture(platform=7))
        self.data['modules'][0]['linkInputs'][0]['sha256'] = d.tree_hash(path); self.save()
        with self.assertRaisesRegex(d.BuildError, 'non-iOS-device'): self.driver()

    def test_source_report_is_exact_regular_files(self):
        driver = self.driver(); rows = driver.source_inputs()
        paths = {x['path'] for x in rows}
        for target in self.project.records:
            for entry in target['sources']:
                for text in entry['paths']:
                    p = Path(text)
                    if p.exists(): self.assertIn(p.relative_to(self.root).as_posix(), paths)
        self.assertNotIn('src/ios/Tests/DoNotCompile.swift', paths)
        self.assertIn('deps/ish/dependency.c', paths)
        self.assertIn('tools/minis-compile.py', paths)
        for row in rows:
            p = self.root / row['path']; self.assertTrue(p.is_file()); self.assertEqual(row['sha256'], d.tree_hash(p))

    def test_fail_report_clears_stale_success_without_compiler(self):
        report = self.args.report; report.write_text('{"compilationSucceeded": true}')
        args = ['--root', str(self.root), '--sdk', str(self.tmp / 'missing-sdk'), '--cache', str(self.manifest),
                '--cache-sha256', d.tree_hash(self.manifest), '--output', str(self.args.output), '--report', str(report), '--plan']
        with patch.object(d, 'load_project', return_value=self.project), patch.object(d.subprocess, 'run') as run, contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(d.main(args), 2); run.assert_not_called()
        value = json.loads(report.read_text())
        self.assertFalse(value['compilationSucceeded']); self.assertFalse(value['buildAttempted']); self.assertEqual(value['outputs'], [])

    def test_cli_plan_never_executes_or_reports_compile_success(self):
        with patch.object(d, 'arguments', return_value=self.args), patch.object(d, 'load_project', return_value=self.project), patch.object(d.subprocess, 'run') as run, contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(d.main([]), 0)
            run.assert_not_called()
        report = json.loads(self.args.report.read_text())
        self.assertEqual(report['status'], 'plan-only')
        self.assertFalse(report['buildAttempted'])
        self.assertFalse(report['compilationSucceeded'])
        self.assertEqual(report['outputs'], [])
        self.assertTrue(report['commands'])
        self.assertFalse(self.args.output.exists())

    def test_missing_package_and_unsupported_setting(self):
        self.data['modules'].pop(); self.save()
        with self.assertRaisesRegex(d.BuildError, 'missing prepared package'): self.driver()
        self.add_package(); self.save()
        self.project.common['UNIMPLEMENTED_CODE_GENERATION'] = 'YES'
        with self.assertRaisesRegex(d.BuildError, 'unsupported build setting'): self.driver()


if __name__ == '__main__':
    unittest.main()
