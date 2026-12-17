#!/usr/bin/env python3
"""Prepare an isolated full source copy for real macOS/Xcode builds.

Never resolves packages or claims compilation succeeded. The caller owns the
copy (normally cloud-output/work/source); the submitted source is not modified.
"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET

SERVICES = ('Apelind', 'WorkerEnvironment', 'WorkerBuild', 'WorkerAgent',
            'WorkerDiagnostics', 'WorkerLogReader')
ENGINE = 'DevKit/Apelin/Apelin.xcodeproj'
APP = 'src/ios/Minis.xcodeproj'
PACKAGES = 'DevKit/Apelin/Packages'
SCHEME = 'MinisDevKitEngine'
MIN_SWIFT = (6, 1)


class PrepareError(ValueError):
    pass


def load_parser(root):
    path = root / 'tools/apelin-preflight.py'
    spec = importlib.util.spec_from_file_location('cloud_apelin_preflight', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.Project


def dumps_pbx(value, level=0):
    """OpenStep serialization, with every scalar quoted to avoid token guessing."""
    indent = '\t' * level
    if isinstance(value, dict):
        rows = ['{']
        rows += [indent + '\t' + dumps_pbx(k) + ' = ' + dumps_pbx(v, level + 1) + ';'
                 for k, v in value.items()]
        return '\n'.join(rows + [indent + '}'])
    if isinstance(value, list):
        return '(' + ', '.join(dumps_pbx(v, level) for v in value) + ')'
    return '"' + str(value).replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n') + '"'


def product(project, name):
    matches = [(key, obj) for key, obj in project.objects.items()
               if obj.get('isa') == 'PBXNativeTarget' and obj.get('name') == name]
    if len(matches) != 1:
        raise PrepareError('Expected exactly one PBXNativeTarget named ' + name)
    key, target = matches[0]
    ref = project.objects.get(target.get('productReference'), {})
    if not ref.get('path'):
        raise PrepareError('Missing productReference path for ' + name)
    return key, target, ref['path']


def scheme(project, names):
    doc = ET.Element('Scheme', LastUpgradeVersion='2600', version='1.3')
    action = ET.SubElement(doc, 'BuildAction', parallelizeBuildables='YES',
                           buildImplicitDependencies='YES')
    entries = ET.SubElement(action, 'BuildActionEntries')
    for name in names:
        key, _, filename = product(project, name)
        item = ET.SubElement(entries, 'BuildActionEntry', buildForTesting='NO',
                             buildForRunning='YES', buildForProfiling='YES',
                             buildForArchiving='YES', buildForAnalyzing='YES')
        ET.SubElement(item, 'BuildableReference', BuildableIdentifier='primary',
                      BlueprintIdentifier=key, BuildableName=filename,
                      BlueprintName=name, ReferencedContainer='container:' + project.path.parent.name)
    ET.SubElement(doc, 'AnalyzeAction', buildConfiguration='Release')
    ET.SubElement(doc, 'ArchiveAction', buildConfiguration='Release', revealArchiveInOrganizer='YES')
    ET.indent(doc)
    return '<?xml version="1.0" encoding="UTF-8"?>\n' + ET.tostring(doc, encoding='unicode') + '\n'


def engine_only(project):
    selected = {product(project, name)[0] for name in SERVICES}
    project.project['targets'] = [key for key in project.project['targets'] if key in selected]
    if set(project.project['targets']) != selected:
        raise PrepareError('A service is absent from PBXProject.targets')
    refs = set()
    for key in selected:
        target = project.objects[key]
        for dep in target.get('dependencies', []):
            if project.objects[dep].get('target') not in selected:
                raise PrepareError('Service dependency leaves engine-only target set: ' + target['name'])
        for dep in target.get('packageProductDependencies', []):
            refs.add(project.objects[dep]['package'])
    project.project['packageReferences'] = [key for key in project.project.get('packageReferences', []) if key in refs]
    attrs = project.project.get('attributes', {}).get('TargetAttributes', {})
    for key in list(attrs):
        if key not in selected:
            del attrs[key]
    # Synchronized groups hold reverse membership exceptions for UI targets.
    # Remove those exception references before graph traversal, otherwise the
    # navigator makes an excluded target (and its entire UI graph) reachable.
    removed_exceptions = {key for key, obj in project.objects.items()
        if obj.get('isa') == 'PBXFileSystemSynchronizedBuildFileExceptionSet'
        and obj.get('target') not in selected}
    for obj in project.objects.values():
        if obj.get('isa') == 'PBXFileSystemSynchronizedRootGroup':
            obj['exceptions'] = [key for key in obj.get('exceptions', [])
                                 if key not in removed_exceptions]
    # Drop unreachable UI phases, package products, and package references too.
    # File/group objects remain when the source navigator references them.
    reached = set()
    def visit(value):
        if isinstance(value, dict):
            for child in value.values():
                visit(child)
        elif isinstance(value, list):
            for child in value:
                visit(child)
        elif value in project.objects and value not in reached:
            reached.add(value)
            visit(project.objects[value])
    visit(project.data['rootObject'])
    project.data['objects'] = {key: obj for key, obj in project.objects.items() if key in reached}
    if any(obj.get('isa') == 'PBXNativeTarget' and obj.get('name') not in SERVICES
           for obj in project.data['objects'].values()):
        raise PrepareError('Unexpected UI target remains reachable')


def deployment(project, names, minimum=None):
    minimum = minimum or os.environ.get("CLOUD_MINIMUM_IOS", "15.0")
    if minimum not in ("15.0", "16.0"):
        raise PrepareError("CLOUD_MINIMUM_IOS must be 15.0 or 16.0")
    owners = [project.project] + [product(project, name)[1] for name in names]
    for owner in owners:
        configs = project.objects[owner['buildConfigurationList']]['buildConfigurations']
        for key in configs:
            settings = project.objects[key].setdefault('buildSettings', {})
            settings['IPHONEOS_DEPLOYMENT_TARGET'] = minimum
            conditions = settings.get('SWIFT_ACTIVE_COMPILATION_CONDITIONS', '$(inherited)')
            if isinstance(conditions, list):
                conditions = ' '.join(conditions)
            tokens = conditions.split()
            if 'MINIS_LEGACY_FILE_PROVIDER' not in tokens:
                tokens.append('MINIS_LEGACY_FILE_PROVIDER')
            settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = ' '.join(tokens)


def read_pins(path):
    data = json.loads(path.read_text())
    if not isinstance(data.get('pins'), list):
        raise PrepareError('Unsupported lock schema: ' + str(path))
    return data['pins']


def exact(pin):
    state = pin['state']
    if state.get('version'):
        return '.package(url: "' + pin['location'] + '", exact: "' + state['version'] + '")'
    return '.package(url: "' + pin['location'] + '", revision: "' + state['revision'] + '")'


def replace_once(text, old, new, label):
    if old == new or new in text:
        return text
    if text.count(old) != 1:
        raise PrepareError('Manifest drift; expected one ' + label)
    return text.replace(old, new, 1)


def toolchain():
    if platform.system() != 'Darwin':
        raise PrepareError('Cloud preparation requires actual macOS/Xcode; Linux fixtures must use --plan-only.')
    def run(args):
        result = subprocess.run(args, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if result.returncode:
            raise PrepareError('Toolchain command failed: ' + ' '.join(args) + '\n' + result.stdout)
        return result.stdout.strip()
    swift = run(['xcrun', 'swiftc', '--version'])
    version = re.search(r'Swift version (\d+)\.(\d+)', swift)
    if not version or tuple(map(int, version.groups())) < MIN_SWIFT:
        raise PrepareError('Reviewed full Agent graph requires Swift >=6.1. Detected: ' + swift +
                           '. Select an actually installed Xcode >=26 with Swift >=6.1; '
                           'macos-26 with setup-xcode latest-stable is recommended, then measured.')
    xcode = run(['xcodebuild', '-version'])
    match = re.search(r'Xcode (\d+)', xcode)
    if not match or int(match[1]) < 26:
        raise PrepareError('Minis modern SDK API guards require Xcode >=26, and Swift >=6.1 for preserved dependencies.')
    sdk = run(['xcrun', '--sdk', 'iphoneos', '--show-sdk-version'])
    sdk_parts = tuple(map(int, sdk.split('.')[:2]))
    if sdk_parts < (26, 2):
        raise PrepareError('Select an iPhoneOS SDK >=26.2 for the native cloud build; deployment follows CLOUD_MINIMUM_IOS (default 15.0).')
    return {'swift': swift, 'xcode': xcode, 'iphoneosSDK': sdk}


def prepare(root, output, plan_only=False):
    root, output = Path(root).resolve(), Path(output).resolve()
    report = {'schema': 1, 'root': str(root), 'status': 'planning', 'buildVerified': False,
              'resolverExecuted': False, 'minimumSwift': '6.1', 'minimumXcode': '26', 'minimumSDK': '26.2',
              'deploymentTarget': os.environ.get('CLOUD_MINIMUM_IOS', '15.0'), 'engineScheme': SCHEME, 'services': list(SERVICES),
              'patches': [], 'inputLocks': [], 'warnings': []}
    output.parent.mkdir(parents=True, exist_ok=True)
    def save():
        output.write_text(json.dumps(report, indent=2, ensure_ascii=False) + '\n')
    try:
        Project = load_parser(root)
        engine = Project(root / ENGINE / 'project.pbxproj')
        app = Project(root / APP / 'project.pbxproj')
        engine_scheme = scheme(engine, SERVICES)
        # Validate the real shared app scheme. Never overwrite a working custom scheme.
        app_scheme_path = root / APP / 'xcshareddata/xcschemes/Minis.xcscheme'
        if app_scheme_path.exists():
            tree = ET.fromstring(app_scheme_path.read_text())
            app_id = product(app, 'Minis')[0]
            if not any(x.get('BlueprintIdentifier') == app_id for x in tree.iter('BuildableReference')):
                raise PrepareError('Shared Minis scheme does not reference actual Minis target ID')
        engine_only(engine)
        deployment(engine, SERVICES)
        deployment(app, ['Minis'])
        release_version = os.environ.get('CLOUD_PACKAGE_VERSION', '1.15.18')
        if not re.fullmatch(r'\d+\.\d+\.\d+', release_version):
            raise PrepareError('CLOUD_PACKAGE_VERSION must be a three-component App/DEB version')
        for target_name in ('Minis', 'MinisShare', 'MinisFileProvider', 'AgentWidgetExtension'):
            owner = product(app, target_name)[1]
            for config_key in app.objects[owner['buildConfigurationList']]['buildConfigurations']:
                settings = app.objects[config_key].setdefault('buildSettings', {})
                settings['MARKETING_VERSION'] = release_version
                settings['INFOPLIST_KEY_CFBundleShortVersionString'] = release_version
        report['appMarketingVersion'] = release_version

        if report['deploymentTarget'] == '15.0':
            for target_name in ('MinisShare', 'MinisFileProvider', 'AgentWidgetExtension'):
                deployment(app, [target_name], '15.0')
            for package_name in ('ApelinKit', 'ApelinFormats', 'ApelinDiagnostics', 'ApelinAgent', 'ApelinToolHost'):
                manifest = root / PACKAGES / package_name / 'Package.swift'
                if manifest.exists():
                    before = manifest.read_text()
                    after = before.replace('.iOS(.v16)', '.iOS(.v15)')
                    manifest.write_text(after)
            toolchain_floor = root / PACKAGES / 'ApelinToolchain/Configuration/Platforms.xcconfig'
            if toolchain_floor.exists():
                toolchain_floor.write_text(toolchain_floor.read_text().replace('IPHONEOS_DEPLOYMENT_TARGET = 16.0', 'IPHONEOS_DEPLOYMENT_TARGET = 15.0'))
            report['warnings'].append('iOS15 compatibility build: declarations lowered only in isolated copy; availability errors and binary floors must still be fixed. No iOS15 runtime claim.')
        # Read every project/package lock, including empty locks. Keep conflicting
        # delivered selections as evidence instead of pretending they were resolved.
        for base in (root / 'DevKit/Apelin', root / 'src/ios'):
            for path in sorted(base.rglob('Package.resolved')):
                report['inputLocks'].append({'path': str(path.relative_to(root)),
                    'sha256': hashlib.sha256(path.read_bytes()).hexdigest(), 'pins': read_pins(path)})
        for name in ('ApelinKit', 'ApelinFormats', 'ApelinDiagnostics', 'ApelinAgent'):
            variants = list((root / PACKAGES / name).glob('Package@swift-*.swift'))
            if variants:
                raise PrepareError('Version-specific manifest would override cloud constraints: ' +
                                   ', '.join(str(p.relative_to(root)) for p in variants))
        agent_lock = root / PACKAGES / 'ApelinAgent/Package.resolved'
        provenance = output.parent / 'provenance/input-locks'
        agent_evidence = agent_lock if agent_lock.exists() else provenance / agent_lock.relative_to(root)
        pins = {p['identity']: p for p in read_pins(agent_evidence)}
        archive = pins['libarchive.xcframework']
        if archive['state'].get('version') != '1.0.1':
            raise PrepareError('Reviewed Agent archive candidate changed; expected libarchive 1.0.1')
        if pins['swift-collections']['state'].get('version') != '1.7.3':
            raise PrepareError('Reviewed collections candidate changed; re-evaluate toolchain gate')
        main_candidate_path = root / 'deps/main-swift/Package.resolved.candidate.json'
        main_pins = {p['identity']: p for p in read_pins(main_candidate_path)}
        collections = main_pins['swift-collections']
        if collections['state'] != {'version': '1.1.4', 'revision': '671108c96644956dddcd89dd59c203dcdb36cec7'}:
            raise PrepareError('Reviewed Collections 1.1.4 source evidence changed')
        report['selectionReview'] = {
            'swift-collections': {'delivered': pins['swift-collections'], 'selected': collections,
                'reason': 'Explicit cloud review: NIO 2.103 and kwwk require >=1.1.0; 1.1.4 satisfies both. '
                          'KWWK uses established Deque append/popFirst/removeAll APIs present in 1.1.4. '
                          'No ContainersPreview/6.4 collection feature is used by this graph.',
                'evidence': 'deps/main-swift/Package.resolved.candidate.json and '
                            'deps/main-swift/src/swift-collections/Sources/DequeModule'}}
        pins['swift-collections'] = collections
        supplemental = json.loads((root / 'deps/agent-swift59/supplemental-pins.json').read_text())
        for pin in supplemental['pins']:
            if pin['identity'] == 'swift-certificates':
                pins[pin['identity']] = {k: pin[k] for k in ('identity', 'location', 'kind', 'state')}
        candidate = {'note': 'Cloud-owned selection candidate, NOT SwiftPM resolver output. '
                     'Actual xcodebuild resolution is mandatory; do not copy this to Package.resolved.',
                     'pins': sorted(pins.values(), key=lambda p: p['identity']), 'version': 2}
        changes = {}
        for name in ('ApelinKit', 'ApelinFormats', 'ApelinDiagnostics', 'ApelinAgent'):
            path = root / PACKAGES / name / 'Package.swift'
            changes[path] = path.read_text()
        kit = root / PACKAGES / 'ApelinKit/Package.swift'
        formats = root / PACKAGES / 'ApelinFormats/Package.swift'
        diag = root / PACKAGES / 'ApelinDiagnostics/Package.swift'
        agent = root / PACKAGES / 'ApelinAgent/Package.swift'
        changes[kit] = replace_once(changes[kit],
            '.package(url: "https://github.com/Lakr233/libarchive.xcframework.git", from: "1.0.0")',
            exact(archive), 'Kit archive URL')
        changes[formats] = replace_once(changes[formats],
            '.package(path: "../../../../deps/local-swift59/libarchive.xcframework")',
            exact(archive), 'Formats local archive')
        # Retain all three diagnostics products and source/API availability patches.
        changes[diag] = replace_once(changes[diag],
            '.package(path: "../../../../deps/local-swift59/icli")',
            '.package(url: "https://github.com/owngoal-dev/icli.git", exact: "1.0.0")', 'Diagnostics local icli')
        changes[diag] = changes[diag].replace(
            '// owngoal-dev/icli, MIT. Exact upstream revision and local source\n'
            '        // changes are recorded in deps/local-swift59/SOURCE-LOCK.json.',
            '// Cloud: upstream icli 1.0.0 retains IcliKit/IcliLaunch/IcliSystem.')
        for name in ('IcliKit', 'IcliLaunch', 'IcliSystem'):
            if '.product(name: "' + name + '"' not in changes[diag]:
                raise PrepareError('Complete diagnostics manifest must retain ' + name)
        changes[formats] = changes[formats].replace(
            '// Full source and exact upstream revisions: deps/local-swift59/SOURCE-LOCK.json.',
            '// Cloud: official archive binary package, same identity/version as ApelinKit.')
        # Reviewed exact transitive selections retain the full modern Agent graph.
        # NIO 2.103 retains the upstream <2.104 iOS runtime constraint.
        changes[agent] = replace_once(changes[agent],
            '.package(url: "https://github.com/apple/swift-nio.git", "2.98.0" ..< "2.104.0")',
            exact(pins['swift-nio']), 'Agent NIO range')
        marker = '        // cloud-prepare: reviewed modern transitive constraints (not a resolved lock).'
        if marker not in changes[agent]:
            extra = [exact(p) + ',' for identity, p in sorted(pins.items())
                     if identity not in {'kwwk', 'swift-nio', 'libarchive.xcframework', 'libgit2.xcframework'}]
            changes[agent] = replace_once(changes[agent], '\n    dependencies: [\n',
                '\n    dependencies: [\n' + marker + '\n' + '\n'.join('        ' + p for p in extra),
                'Agent dependencies')
        for path, text in changes.items():
            if path.read_text() != text:
                report['patches'].append({'path': str(path.relative_to(root)),
                    'beforeSHA256': hashlib.sha256(path.read_bytes()).hexdigest(),
                    'afterSHA256': hashlib.sha256(text.encode()).hexdigest(),
                    'reason': 'Cloud remote package identity/version constraints; full products and sources retained'})
        report['candidate'] = candidate
        report['targetIDs'] = {name: product(engine, name)[0] for name in SERVICES}
        report['toolchainRecommendation'] = ('Use GitHub-hosted macos-26 with setup-xcode latest-stable only '
            'if the installed compiler passes Swift >=6.1 and SDK >=26. Xcode marketing version alone '
            'is insufficient. Xcode 26.2/Swift 6.2 meets this checked minimum. '
            'No Xcode 27 image or custom runner label is required. Collections 1.1.4 is the explicit '
            'cloud-reviewed selection; other modern dependency versions are retained.')
        if plan_only:
            report['status'] = 'planned-unverified'
            report['warnings'].append('Plan only: no source mutation or Xcode execution.')
            save()
            return report
        report['toolchain'] = toolchain()
        # A new cloud-owned graph must be resolved afresh. Archive byte-exact
        # delivered locks outside package discovery, then remove only the copy's
        # stale locks. Never install our candidate as Package.resolved.
        report['removedInputLocks'] = []
        for row in report['inputLocks']:
            path = root / row['path']
            backup = provenance / row['path']
            backup.parent.mkdir(parents=True, exist_ok=True)
            if backup.exists() and backup.read_bytes() != path.read_bytes():
                raise PrepareError('Refusing to overwrite original lock provenance: ' + str(backup))
            shutil.copyfile(path, backup)
            path.unlink()
            report['removedInputLocks'].append({'path': row['path'], 'provenance': str(backup),
                                                'sha256': row['sha256']})
        writes = dict(changes)
        writes[root / ENGINE / 'project.pbxproj'] = '// !$*UTF8*$!\n' + dumps_pbx(engine.data) + '\n'
        writes[root / APP / 'project.pbxproj'] = '// !$*UTF8*$!\n' + dumps_pbx(app.data) + '\n'
        writes[root / ENGINE / ('xcshareddata/xcschemes/' + SCHEME + '.xcscheme')] = engine_scheme
        if not app_scheme_path.exists():
            writes[app_scheme_path] = scheme(app, ['Minis'])
        provider = root / 'src/ios/Configs/ProviderCustomization.xcconfig'
        if not provider.exists():
            writes[provider] = provider.with_suffix('.xcconfig.example').read_text()
            report['warnings'].append('ProviderCustomization.xcconfig copied from example; no user credentials supplied.')
        for path, text in writes.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        candidate_path = output.parent / 'cloud-package-selection.candidate.json'
        candidate_path.write_text(json.dumps(candidate, indent=2) + '\n')
        report['candidatePath'] = str(candidate_path)
        report['status'] = 'prepared-awaiting-real-resolver'
        report['warnings'].append('Official binaryTarget artifacts are allowed. iOS16 deployment is a build setting; '
                                  'artifact minimum OS, link result and device runtime still require verification.')
        save()
        return report
    except Exception as error:
        report['status'] = 'failed'
        report['error'] = str(error)
        save()
        raise


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', required=True, type=Path, help='Isolated complete source working copy to modify')
    parser.add_argument('--output', required=True, type=Path, help='Preparation JSON evidence (also on failure)')
    parser.add_argument('--plan-only', action='store_true', help='Inspect only; no source writes or toolchain execution')
    args = parser.parse_args(argv)
    # The coordinator invokes this script from the submitted tree against its copy.
    # Refuse accidental in-place mutation even when launched from another cwd.
    submitted_root = Path(__file__).resolve().parent.parent
    if not args.plan_only and args.root.resolve() == submitted_root:
        parser.error('--root must be an isolated full working copy, not the submitted script tree')
    try:
        report = prepare(args.root, args.output, args.plan_only)
    except Exception as error:
        print('cloud-prepare: ' + str(error), file=sys.stderr)
        return 1
    print(json.dumps({'status': report['status'], 'report': str(args.output)}))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
