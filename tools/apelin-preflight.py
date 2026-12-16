#!/usr/bin/env python3
"""Fail-closed, stdlib-only Xcode source inventory and Apelin preflight.
Not an Xcode replacement or a compiler. --plan can succeed; buildReady never does.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import zipfile


class ProjectError(ValueError):
    pass


def parse_pbx(text):
    """Parse OpenStep plist syntax (not project comments or regex membership)."""
    token = re.compile(r'\s+|/\*.*?\*/|//[^\n]*|"(?:\\.|[^"\\])*"|[{}()=;,]|[^\s{}()=;,"]+', re.S)
    values, end = [], 0
    for match in token.finditer(text):
        if match.start() != end:
            raise ProjectError("unsupported plist syntax at byte %d" % end)
        end = match.end()
        value = match.group()
        if not value.isspace() and not value.startswith(('/*', '//')):
            values.append(value)
    if end != len(text):
        raise ProjectError("truncated plist at byte %d" % end)
    index = 0

    def take():
        nonlocal index
        if index >= len(values):
            raise ProjectError("unexpected end of plist")
        value = values[index]
        index += 1
        return value

    def expect(value):
        got = take()
        if got != value:
            raise ProjectError("expected %s, got %s" % (value, got))

    def atom(value):
        if value.startswith('"'):
            # OpenStep permits escaped punctuation and octal escapes.
            return re.sub(r'\\([0-7]{1,3}|.)', lambda m: chr(int(m[1], 8)) if m[1][0] in '01234567' else {'n': '\n', 'r': '\r', 't': '\t'}.get(m[1], m[1]), value[1:-1])
        return value

    def read():
        first = take()
        if first == '{':
            result = {}
            while values[index] != '}':
                key = atom(take())
                expect('=')
                if key in result:
                    raise ProjectError("duplicate key %s" % key)
                result[key] = read()
                expect(';')
            take()
            return result
        if first == '(':
            result = []
            while values[index] != ')':
                result.append(read())
                if values[index] == ',':
                    take()
                elif values[index] != ')':
                    raise ProjectError("missing array comma")
            take()
            return result
        if first in '} ) = ; ,'.split():
            raise ProjectError("unexpected token %s" % first)
        return atom(first)
    try:
        result = read()
    except IndexError as error:
        raise ProjectError("truncated plist") from error
    if index != len(values):
        raise ProjectError("trailing plist tokens")
    return result


SOURCE_EXT = {'.swift', '.m', '.mm', '.c', '.cc', '.cpp', '.cxx', '.s', '.S', '.metal'}
HEADER_EXT = {'.h', '.hpp', '.hh', '.modulemap'}
RESOURCE_DIRS = {'.xcassets', '.bundle', '.xcdatamodeld', '.xcstickers'}


class Project:
    def __init__(self, path):
        self.path = Path(path).resolve()
        self.base = self.path.parent.parent
        self.data = parse_pbx(self.path.read_text())
        self.objects = self.data['objects']
        self.project = self.objects[self.data['rootObject']]
        self.paths, self.issues = {}, []
        self._paths(self.project['mainGroup'], self.base, set())
        self.targets = {obj['name']: key for key, obj in self.objects.items() if obj.get('isa') == 'PBXNativeTarget'}

    def _paths(self, key, parent, seen):
        if key in seen:
            raise ProjectError("group cycle at %s" % key)
        obj = self.objects[key]
        tree = obj.get('sourceTree', '<group>')
        part = obj.get('path', '')
        if tree in ('<group>', 'SOURCE_ROOT'):
            path = (parent if tree == '<group>' else self.base) / part
        elif tree == '<absolute>':
            path = Path(part)
        else:
            path = Path('$' + tree) / part
        if key in self.paths and self.paths[key] != path:
            raise ProjectError("ambiguous group path at %s" % key)
        self.paths[key] = path
        for child in obj.get('children', []):
            self._paths(child, path, seen | {key})

    def file(self, key):
        obj = self.objects[key]
        if obj['isa'] == 'PBXVariantGroup':
            return [str(self.paths[child]) for child in obj.get('children', [])]
        return [str(self.paths.get(key, Path('$UNRESOLVED') / obj.get('path', key)))]

    def config(self, owner, name):
        configs = self.objects[owner['buildConfigurationList']]['buildConfigurations']
        for key in configs:
            obj = self.objects[key]
            if obj['name'] == name:
                return obj
        raise ProjectError("missing %s configuration" % name)

    def inventory(self, root, configuration):
        if root not in self.targets:
            raise ProjectError("missing target %s" % root)
        owners = {obj.get('productReference'): key for key, obj in self.objects.items() if obj.get('isa') == 'PBXNativeTarget'}
        ordered, visiting = [], set()

        def visit(key):
            if key in ordered:
                return
            if key in visiting:
                raise ProjectError("target dependency cycle")
            visiting.add(key)
            target = self.objects[key]
            deps = [self.objects[item].get('target') for item in target.get('dependencies', [])]
            for phase in target.get('buildPhases', []):
                obj = self.objects[phase]
                if obj['isa'] == 'PBXCopyFilesBuildPhase':
                    deps.extend(owners.get(self.objects[item].get('fileRef')) for item in obj.get('files', []))
            for dep in deps:
                if dep:
                    visit(dep)
            visiting.remove(key)
            ordered.append(key)
        visit(self.targets[root])
        results = []
        for key in ordered:
            target = self.objects[key]
            if 'test' in target.get('productType', '').lower():
                raise ProjectError("build closure unexpectedly contains test target %s" % target['name'])
            config = self.config(target, configuration)
            settings = dict(self.config(self.project, configuration).get('buildSettings', {}))
            settings.update(config.get('buildSettings', {}))
            record = {'id': key, 'name': target['name'], 'productType': target['productType'], 'settings': settings,
                      'sources': [], 'resources': [], 'headers': [], 'frameworks': [], 'copies': [], 'scripts': [], 'synchronizedGroups': [], 'packages': []}
            for phase_key in target.get('buildPhases', []):
                phase = self.objects[phase_key]
                kind = phase['isa']
                if kind == 'PBXShellScriptBuildPhase':
                    record['scripts'].append({'name': phase.get('name', phase_key), 'outputs': phase.get('outputPaths', []), 'script': phase.get('shellScript', '')})
                    continue
                category = {'PBXSourcesBuildPhase': 'sources', 'PBXResourcesBuildPhase': 'resources', 'PBXHeadersBuildPhase': 'headers', 'PBXFrameworksBuildPhase': 'frameworks', 'PBXCopyFilesBuildPhase': 'copies'}.get(kind)
                if category is None:
                    self.issues.append('unhandled phase %s in %s' % (kind, target['name']))
                    continue
                for item in phase.get('files', []):
                    build = self.objects[item]
                    paths = self.file(build['fileRef']) if 'fileRef' in build else []
                    record[category].append({'buildFile': item, 'paths': paths, 'productRef': build.get('productRef'), 'settings': build.get('settings', {}), 'destination': phase.get('dstPath'), 'destinationSubfolder': phase.get('dstSubfolderSpec')})
            for group_key in target.get('fileSystemSynchronizedGroups', []):
                self._synchronized(record, key, group_key)
            for product in target.get('packageProductDependencies', []):
                obj = self.objects[product]
                package = self.objects.get(obj.get('package'), {})
                record['packages'].append({'product': obj['productName'], 'reference': obj.get('package'), 'package': package})
            for category in ('sources', 'resources', 'headers'):
                record[category].sort(key=lambda entry: entry['paths'])
            results.append(record)
        return results
    def _synchronized(self, record, target_key, group_key):
        group = self.objects[group_key]
        root = self.paths[group_key]
        excluded, overrides = [], {}
        for exception_key in group.get('exceptions', []):
            exception = self.objects[exception_key]
            if exception.get('target') != target_key:
                continue
            excluded.extend(exception.get('membershipExceptions', []))
            for field in ('additionalCompilerFlagsByRelativePath', 'attributesByRelativePath', 'platformFiltersByRelativePath'):
                if exception.get(field):
                    overrides[field] = exception[field]
                    self.issues.append('synchronized overrides need evaluation: %s/%s' % (root, field))
        record['synchronizedGroups'].append({'path': str(root), 'excluded': excluded, 'overrides': overrides})
        if not root.is_dir():
            self.issues.append('missing synchronized directory: %s' % root)
            return
        explicit = set(group.get('explicitFolders', []))
        # Walk ONLY synchronized groups attached to this target. Vendor packages,
        # tests and extension source trees are never globally globbed into Minis.
        for directory, dirs, names in os.walk(root, followlinks=False):
            base = Path(directory)
            dirs[:] = sorted(d for d in dirs if not d.startswith('.'))
            candidates = []
            for name in list(dirs):
                path = base / name
                relative = path.relative_to(root).as_posix()
                if any(relative == item or relative.startswith(item.rstrip('/') + '/') for item in excluded):
                    dirs.remove(name)
                elif path.is_symlink():
                    dirs.remove(name)
                    self.issues.append('synchronized symlink directory requires review: %s' % path)
                elif path.suffix in RESOURCE_DIRS or relative in explicit:
                    dirs.remove(name)
                    candidates.append(path)
            candidates.extend(base / name for name in sorted(names) if not name.startswith('.'))
            for path in candidates:
                relative = path.relative_to(root).as_posix()
                if any(relative == item or relative.startswith(item.rstrip('/') + '/') for item in excluded):
                    continue
                if path.suffix in SOURCE_EXT:
                    category = 'sources'
                elif path.suffix in HEADER_EXT:
                    category = 'headers'
                else:
                    category = 'resources'
                if path.suffix == '.metal':
                    self.issues.append('Metal compiler required: %s' % path)
                if path.is_symlink():
                    self.issues.append('synchronized symlink requires review: %s' % path)
                if not any(str(path) in item['paths'] for item in record[category]):
                    record[category].append({'paths': [str(path)], 'synchronizedGroup': group_key,
                                             'relativePath': relative, 'settings': {}})


def expand_path(value, source_root):
    return value.replace('$(SRCROOT)', str(source_root)).replace('${SRCROOT}', str(source_root))


def external_checks(root, environ):
    """No writes: reject inconsistent bootstrap and any preexisting deb."""
    checks = []
    def add(key, status, message):
        checks.append({'id': key, 'status': status, 'message': message})
    required = ('APELIN_PROJECT_ROOT', 'APELIN_PACKAGE_DIR', 'APELIN_BOOTSTRAP',
                'APELIN_ARCHITECTURE', 'APELIN_BUILD_ID', 'TMPDIR', 'APELIN_CONFIGURATION')
    missing = [key for key in required if not environ.get(key)]
    if 'APELIN_PREFIX' not in environ:
        missing.append('APELIN_PREFIX (may be empty on roothide, but must be set)')
    add('external.environment', 'blocked' if missing else 'observed', 'missing: ' + ', '.join(missing) if missing else 'All external environment keys present.')
    actual = (environ.get('APELIN_BOOTSTRAP'), environ.get('APELIN_ARCHITECTURE'), environ.get('APELIN_PREFIX'))
    valid = actual in [('rootless', 'iphoneos-arm64', '/var/jb'), ('roothide', 'iphoneos-arm64e', '')]
    add('external.bootstrap', 'observed' if valid else 'blocked', 'Expected rootless:iphoneos-arm64:/var/jb or roothide:iphoneos-arm64e:<empty>; got %r' % (actual,))
    project = environ.get('APELIN_PROJECT_ROOT')
    valid = bool(project) and Path(project).is_dir() and Path(project).resolve() == root.resolve()
    add('external.root', 'observed' if valid else 'blocked', 'APELIN_PROJECT_ROOT must be this imported source root.')
    for key in ('APELIN_PACKAGE_DIR', 'TMPDIR'):
        value = environ.get(key)
        folder = Path(value) if value else None
        valid = bool(folder) and folder.is_absolute() and folder.is_dir() and os.access(folder, os.W_OK)
        add('external.' + key.lower(), 'observed' if valid else 'blocked', '%s must be an existing writable absolute directory.' % key)
        if key == 'APELIN_PACKAGE_DIR' and folder and folder.is_dir():
            names = sorted(item.name for item in folder.iterdir() if item.name.endswith('.deb'))
            add('external.package-output', 'blocked' if names else 'observed',
                'Refusing preexisting .deb entries: ' + ', '.join(names) if names else 'No existing .deb; future driver must atomically publish exactly one regular .deb after success. This revision publishes none.')
            inside = folder.resolve() == root.resolve() or root.resolve() in folder.resolve().parents
            add('external.package-location', 'blocked' if inside else 'observed', 'Package output must be outside source root, in Apelin per-build work directory.')
    return checks


def inspect_native(root, item):
    path = root / item['path']
    kind = item['kind']
    status = 'observed'
    message = '%s exists; presence is NOT ABI/link validation.' % item['path']
    try:
        if kind in ('directory', 'xcframework'):
            if not path.is_dir():
                raise ValueError('missing directory')
            if kind == 'xcframework':
                with (path / 'Info.plist').open('rb') as stream:
                    info = plistlib.load(stream)
                slices = [lib for lib in info.get('AvailableLibraries', []) if lib.get('SupportedPlatform') == 'ios' and not lib.get('SupportedPlatformVariant') and 'arm64' in lib.get('SupportedArchitectures', [])]
                if not slices:
                    raise ValueError('no ios device arm64 slice in XCFramework Info.plist')
                for lib in slices:
                    binary = path / lib['LibraryIdentifier'] / lib['LibraryPath']
                    if not binary.exists():
                        raise ValueError('slice library missing: %s' % binary)
                message += ' Selected candidate slice(s): ' + ', '.join(lib['LibraryIdentifier'] for lib in slices)
        else:
            if not path.is_file() or path.stat().st_size == 0:
                raise ValueError('missing or empty file')
            with path.open('rb') as stream:
                magic = stream.read(8)
            if kind == 'archive' and (magic != b'!<arch>\n' or path.stat().st_size <= 8):
                raise ValueError('not a nonempty ar archive')
            if kind == 'macho' and magic[:4] not in (b'\xcf\xfa\xed\xfe', b'\xfe\xed\xfa\xcf', b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca'):
                raise ValueError('not Mach-O/fat magic')
            if kind == 'rootfs':
                with zipfile.ZipFile(path) as archive:
                    names = archive.namelist()
                    if 'alpine-rootfs/meta.db' not in names or not any(name.startswith('alpine-rootfs/data/') for name in names):
                        raise ValueError('not expected fakefs archive: missing alpine-rootfs/meta.db or data/')
                    if any(name.startswith('/') or '..' in Path(name).parts for name in names):
                        raise ValueError('unsafe rootfs ZIP member path')
    except (OSError, ValueError, KeyError, plistlib.InvalidFileException, EOFError, zipfile.BadZipFile) as error:
        status, message = 'blocked', '%s: %s; prepare with %s' % (item['path'], error, item['producer'])
    return {'id': 'native.' + item['path'], 'status': status, 'message': message, 'kind': kind}


def tool_check(name, variable, environ):
    value = environ.get(variable) or name
    # Overrides are one executable path/name, not arbitrary shell commands.
    executable = shutil.which(value)
    if not executable:
        return {'id': 'tool.' + name, 'status': 'blocked', 'message': 'Missing executable %s (override %s as a single path); install compatible device-native toolchain, not desktop Linux binaries.' % (value, variable)}
    result = {'id': 'tool.' + name, 'status': 'observed', 'path': executable,
              'message': 'Executable found; capability and device ABI are unverified.'}
    if name in ('swiftc', 'clang', 'clang++'):
        try:
            probe = subprocess.run([executable, '--version'], capture_output=True, text=True, timeout=15)
            result['version'] = (probe.stdout + probe.stderr).strip()[:1000]
            if probe.returncode:
                result.update(status='blocked', message='--version failed with status %d' % probe.returncode)
        except (OSError, subprocess.SubprocessError) as error:
            result.update(status='blocked', message='Cannot execute tool: %s' % error)
    return result


def make_report(root, manifest, configuration, external=False):
    report = {'schemaVersion': 1, 'adapterStatus': 'preflight-only', 'buildReady': False,
              'buildAttempted': False, 'artifactsProduced': [], 'configuration': configuration,
              'sourceRoot': str(root), 'checks': [], 'unfinishedStages': manifest['unfinishedStages'],
              'limitations': ['Settings are a raw project+target merge, not evaluated xcconfig/build settings.',
                              'Synchronized file classification is conservative; unknown overrides are blockers.',
                              'No SDK compiler capability, full package graph, ABI, signing or device runtime validation is implied.']}
    checks = report['checks']
    def add(key, status, message, **extra):
        checks.append(dict(id=key, status=status, message=message, **extra))
    path = root / manifest['project']
    try:
        project = Project(path)
        targets = project.inventory(manifest['rootTarget'], configuration)
        report['projectSHA256'] = hashlib.sha256(path.read_bytes()).hexdigest()
        report['targets'] = targets
        add('project.inventory', 'observed', 'Resolved build closure from target dependencies, embed phases, explicit build files and attached synchronized groups.', targets=[target['name'] for target in targets])
        for issue in project.issues:
            add('project.unsupported', 'blocked', issue)
        for target in targets:
            generated = {expand_path(output, project.base) for script in target['scripts'] for output in script['outputs']}
            missing, generated_missing = [], []
            for category in ('sources', 'resources', 'headers'):
                for item in target[category]:
                    for raw in item['paths']:
                        if not Path(raw).exists():
                            (generated_missing if raw in generated else missing).append(raw)
            if missing:
                add('inputs.' + target['name'], 'blocked', 'Missing target input(s), not optional.', paths=sorted(set(missing)))
            if generated_missing:
                add('generated.' + target['name'], 'blocked', 'Build-phase outputs absent; future driver must generate in build staging, not import stale files.', paths=generated_missing)
            settings = target['settings']
            add('settings.' + target['name'], 'unverified', 'Raw settings only; device iOS version is unknown, deployment setting is not SDK minimum.', deploymentTarget=settings.get('IPHONEOS_DEPLOYMENT_TARGET'), swiftLanguageMode=settings.get('SWIFT_VERSION'))
            for field in ('INFOPLIST_FILE', 'CODE_SIGN_ENTITLEMENTS', 'SWIFT_OBJC_BRIDGING_HEADER'):
                value = settings.get(field)
                if value:
                    expanded = Path(expand_path(value, project.base))
                    if not expanded.is_absolute():
                        expanded = project.base / expanded
                    add('input.' + target['name'] + '.' + field, 'observed' if expanded.is_file() else 'blocked', str(expanded))
            for package in target['packages']:
                reference = package['package']
                if reference.get('isa') == 'XCLocalSwiftPackageReference':
                    package_path = (project.base / reference['relativePath'] / 'Package.swift').resolve()
                    add('package.' + target['name'] + '.' + package['product'], 'unverified' if package_path.is_file() else 'blocked', 'Local manifest %s; product closure, transitive remote packages and build products not resolved.' % package_path)
                else:
                    add('package.' + target['name'] + '.' + package['product'], 'blocked', 'External Swift package product requires pinned offline source/artifact graph, module maps, resources and matching toolchain builds.', repository=reference.get('repositoryURL'), requirement=reference.get('requirement'))
        locks = sorted(str(path) for path in (root / 'src/ios').rglob('Package.resolved'))
        add('packages.lock', 'unverified' if locks else 'blocked', 'Found lockfiles; full graph/cache not verified.' if locks else 'No app Package.resolved found. Version ranges are not reproducible offline resolution.', paths=locks)
        report['summary'] = [{'name': target['name'], 'sources': len(target['sources']), 'resources': len(target['resources']), 'packages': [package['product'] for package in target['packages']], 'synchronizedGroups': target['synchronizedGroups']} for target in targets]
    except (OSError, ValueError, KeyError, TypeError) as error:
        add('project.inventory', 'blocked', str(error))
        report['targets'] = []
    engine = root / manifest['enginePath']
    add('engine.vendor', 'observed' if (engine / 'Packages/ApelinKit/Package.swift').is_file() else 'blocked', 'Isolated vendor source expected at %s. Namespace %s. Presence is not engine compilation.' % (engine, manifest['namespace']))
    package_manifests = []
    if engine.is_dir():
        for package in sorted((engine / 'Packages').glob('*/Package.swift')):
            text = package.read_text()
            package_manifests.append({'path': str(package), 'sha256': hashlib.sha256(text.encode()).hexdigest(),
                                      'declaredRemoteURLs': re.findall(r'\.package\(url:\s*"([^"]+)"', text)})
    report['enginePackageManifests'] = package_manifests
    for name, variable in manifest['requiredTools'].items():
        checks.append(tool_check(name, variable, os.environ))
    sdk_value = os.environ.get('SDKROOT')
    sdk = Path(sdk_value) if sdk_value else None
    if not sdk or not sdk.is_dir():
        add('sdk.root', 'blocked', 'SDKROOT is missing/not a directory. Bind a legitimate iPhoneOS SDK in Apelin; no SDK is downloaded or assumed.')
    else:
        info = {}
        for name in ('SDKSettings.json', 'SDKSettings.plist'):
            if (sdk / name).is_file():
                try:
                    with (sdk / name).open('rb') as stream:
                        info = json.load(stream) if name.endswith('.json') else plistlib.load(stream)
                    break
                except (OSError, ValueError, plistlib.InvalidFileException):
                    pass
        canonical = info.get('CanonicalName', '')
        add('sdk.platform', 'observed' if canonical.startswith('iphoneos') else 'blocked', 'SDK CanonicalName must identify iphoneos, not simulator/macOS.', canonicalName=canonical, version=info.get('Version'))
        for name in ('Foundation', 'UIKit', 'SwiftUI'):
            framework = sdk / 'System/Library/Frameworks' / (name + '.framework')
            add('sdk.framework.' + name, 'observed' if framework.is_dir() else 'blocked', str(framework))
        add('sdk.compatibility', 'unverified', 'Compiler must import this SDK Swift modules/overlays and link arm64-apple-ios. Validate actual APIs and availability; do not infer iOS 26 from test-target settings or assume deployment 16 means SDK 16 suffices.')
    for item in manifest['nativeInputs']:
        checks.append(inspect_native(root, item))
    if external:
        checks.extend(external_checks(root, os.environ))
    for name, message in manifest['unfinishedStages'].items():
        add('unfinished.' + name, 'unfinished', message)
    report['blockerCount'] = sum(check['status'] in ('blocked', 'unfinished') for check in checks)
    report['observedCount'] = sum(check['status'] == 'observed' for check in checks)
    report['unverifiedCount'] = sum(check['status'] == 'unverified' for check in checks)
    return report


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--check', action='store_true', help='preflight (default); exit 2 while not build-ready')
    mode.add_argument('--plan', action='store_true', help='inventory/report only; exit 0 if project parsing succeeded, NOT build readiness')
    mode.add_argument('--build', action='store_true', help='fail closed: compiler driver is unfinished, creates no package')
    parser.add_argument('--external', action='store_true', help='also validate Apelin external environment/output contract')
    parser.add_argument('--configuration', choices=('Debug', 'Release'), help='defaults to Apelin debug/release, otherwise Release')
    parser.add_argument('--json', action='store_true', help='machine-readable report on stdout')
    parser.add_argument('--report', type=Path, help='atomically write the same JSON report to this path')
    args = parser.parse_args(argv)
    root = Path(__file__).resolve().parent.parent
    try:
        manifest = json.loads((root / 'tools/apelin-build-manifest.json').read_text())
        inherited = os.environ.get('APELIN_CONFIGURATION', 'release')
        configuration = args.configuration or {'debug': 'Debug', 'release': 'Release'}.get(inherited, 'Release')
        report = make_report(root, manifest, configuration, args.external)
        if args.external and inherited not in ('debug', 'release'):
            report['checks'].append({'id': 'external.configuration', 'status': 'blocked', 'message': 'APELIN_CONFIGURATION must be debug or release.'})
            report['blockerCount'] += 1
    except (OSError, ValueError, KeyError) as error:
        report = {'schemaVersion': 1, 'adapterStatus': 'preflight-only', 'buildReady': False,
                  'buildAttempted': False, 'artifactsProduced': [], 'checks': [{'id': 'manifest', 'status': 'blocked', 'message': str(error)}], 'blockerCount': 1}
    output = json.dumps(report, ensure_ascii=False, indent=2) + '\n'
    if args.report:
        try:
            args.report.parent.mkdir(parents=True, exist_ok=True)
            with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', dir=args.report.parent, delete=False) as stream:
                stream.write(output)
                temporary = stream.name
            os.replace(temporary, args.report)
        except OSError as error:
            print('error: cannot write report: %s' % error, file=sys.stderr)
            return 2
    if args.json:
        sys.stdout.write(output)
    else:
        print('Minis Apelin source adapter: PREFLIGHT ONLY; buildReady=false; no compilation or artifacts.')
        for target in report.get('summary', []):
            print('  %s: %d source entries, %d resource entries; packages %s' % (target['name'], target['sources'], target['resources'], ', '.join(target['packages']) or '(none)'))
        for check in report['checks']:
            if check['status'] in ('blocked', 'unfinished'):
                print('[%s] %s: %s' % (check['status'].upper(), check['id'], check['message']))
                for path in check.get('paths', []):
                    print('    ' + path)
        print('No build is available in this revision. See docs/APELIN-BUILD.md; --json includes all checks and inventory.')
    valid = any(check['id'] == 'project.inventory' and check['status'] == 'observed' for check in report['checks'])
    if args.plan and valid:
        return 0
    return 2


if __name__ == '__main__':
    raise SystemExit(main())
