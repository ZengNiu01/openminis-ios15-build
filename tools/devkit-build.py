#!/usr/bin/env python3
"""Offline direct-swiftc builder for the isolated DevKit daemon and five workers.
No package resolution, downloads, signing, installation, Xcode, or binary fallback.
Cache hashes are consistency/provenance checks, not a signature of a trusted builder.
"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile

TARGETS = {
    'Apelind': 'usr/libexec/zengniu-minis-devkitd',
    'WorkerEnvironment': 'usr/libexec/zengniu-minis-devkit/apelin-environment',
    'WorkerBuild': 'usr/libexec/zengniu-minis-devkit/apelin-build',
    'WorkerAgent': 'usr/libexec/zengniu-minis-devkit/apelin-agent',
    'WorkerDiagnostics': 'usr/libexec/zengniu-minis-devkit/apelin-diagnostics',
    'WorkerLogReader': 'usr/libexec/zengniu-minis-devkit/apelin-log-reader',
}
HEX = re.compile(r'^[0-9a-f]{64}$')
NAME = re.compile(r'^[A-Za-z_][A-Za-z0-9_]*$')


class BuildError(ValueError):
    pass


def fail(message):
    raise BuildError(message)


def sha256(path):
    digest = hashlib.sha256()
    with Path(path).open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def tree_sha256(root):
    """Sorted F/L records, path + NUL + content SHA256/link text + LF.

    Includes hidden files; ignores no source/package files. Does not follow links.
    Directories and permissions are not inputs. Links must remain inside root.
    """
    root = Path(root).resolve(strict=True)
    if not root.is_dir():
        fail('not a directory: %s' % root)
    records = []
    for directory, dirs, files in os.walk(root, followlinks=False):
        for name in sorted(dirs + files):
            path = Path(directory) / name
            relative = path.relative_to(root).as_posix()
            if '\n' in relative or '\x00' in relative:
                fail('unsupported newline/NUL in path: %r' % relative)
            if path.is_symlink():
                try:
                    path.resolve(strict=True).relative_to(root)
                except (ValueError, OSError, RuntimeError):
                    fail('escaping or broken symlink: %s' % path)
                records.append(('L', relative, os.readlink(path)))
            elif path.is_file():
                records.append(('F', relative, sha256(path)))
            elif not path.is_dir():
                fail('unsupported special file: %s' % path)
    digest = hashlib.sha256()
    for kind, path, value in sorted(records, key=lambda item: item[1]):
        digest.update((kind + '\0' + path + '\0' + value + '\n').encode('utf-8'))
    return digest.hexdigest()


def inside(root, relative, directory=False):
    if not isinstance(relative, str) or not relative or '\n' in relative:
        fail('cache path must be a nonempty one-line relative path')
    path = Path(relative)
    if path.is_absolute() or any(part in ('.', '..') for part in relative.split('/')):
        fail('unsafe cache path: %s' % relative)
    result = root / path
    try:
        result.resolve(strict=True).relative_to(root.resolve())
    except (OSError, ValueError):
        fail('missing or escaping cache path: %s' % relative)
    current = result
    while current != root:
        if current.is_symlink():
            fail('cache symlinks are unsupported: %s' % relative)
        current = current.parent
    if directory and not result.is_dir() or not directory and not result.is_file():
        fail('wrong cache path type: %s' % relative)
    return result


def project_class():
    path = Path(__file__).with_name('apelin-preflight.py')
    spec = importlib.util.spec_from_file_location('devkit_xcode_inventory', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.Project


def select_sources(vendor, configuration):
    project = project_class()(vendor / 'Apelin.xcodeproj/project.pbxproj')
    results = []
    for name, destination in TARGETS.items():
        closure = project.inventory(name, configuration)
        if len(closure) != 1 or closure[0]['name'] != name:
            fail('%s: unexpected native dependency closure; explicit port required' % name)
        record = closure[0]
        if record['productType'] != 'com.apple.product-type.tool':
            fail('%s: expected executable tool target' % name)
        if record['scripts'] or record['copies']:
            fail('%s: unsupported script/copy phase; refusing to skip it' % name)
        for entry in record['frameworks']:
            if entry.get('paths') or not entry.get('productRef'):
                fail('%s: native framework entry needs explicit port' % name)
        sources = []
        for entry in record['sources']:
            if entry.get('settings'):
                fail('%s: per-file compiler settings need explicit port' % name)
            for text in entry['paths']:
                path = Path(text).resolve(strict=True)
                try:
                    path.relative_to(vendor)
                except ValueError:
                    fail('%s: source outside vendor root: %s' % (name, path))
                if path.suffix != '.swift':
                    fail('%s: non-Swift source requires explicit compiler port: %s' % (name, path))
                if path in sources:
                    fail('%s: duplicate source: %s' % (name, path))
                sources.append(path)
        if not sources or not any(path.name == 'main.swift' for path in sources):
            fail('%s: no selected main.swift' % name)
        settings = record['settings']
        for key in ('SWIFT_OBJC_BRIDGING_HEADER', 'OTHER_SWIFT_FLAGS', 'SWIFT_OBJC_INTERFACE_HEADER_NAME'):
            if settings.get(key):
                fail('%s: unsupported %s requires explicit port' % (name, key))
        if settings.get('SWIFT_VERSION') not in ('5.0', '5'):
            fail('%s: unreviewed Swift language mode' % name)
        results.append({'target': name, 'destination': destination,
                        'sources': [str(path) for path in sorted(sources)],
                        'products': [item['product'] for item in record['packages']]})
    if project.issues:
        fail('Xcode source inventory is incomplete: ' + '; '.join(project.issues))
    return results


def check_namespace(vendor):
    required = {
        'Shared/Protocol/AppProtocol.swift': ['com.zengniu.minis.devkit.service', 'com.zengniu.minis.devkit.client', '/Applications/ZengniuMinis.app/ZengniuMinis'],
        'Apelind/main.swift': ['/usr/libexec/zengniu-minis-devkitd'],
        'Packages/ApelinKit/Sources/ApelinProtocol/Worker/WorkerRole.swift': ['/usr/libexec/zengniu-minis-devkit/'],
    }
    for relative, markers in required.items():
        text = (vendor / relative).read_text()
        for marker in markers:
            if marker not in text:
                fail('isolated namespace guard missing %r in %s' % (marker, relative))


def read_cache(path, vendor_digest, selected, target, configuration):
    """Verify every cached file, then expose only declared include/link inputs."""
    manifest = json.loads(path.read_text())
    root = path.parent.resolve()
    if manifest.get('schemaVersion') != 1:
        fail('cache schemaVersion must be 1')
    provenance = manifest.get('provenance', {})
    if provenance.get('sourceTreeSha256') != vendor_digest or provenance.get('builtFromSource') is not True:
        fail('cache sourceTreeSha256/builtFromSource mismatch: rebuild dependencies from isolated vendor tree')
    if not isinstance(provenance.get('builder'), str) or not provenance['builder'].strip():
        fail('cache provenance.builder is required (hashes alone are not publisher authentication)')
    environment = manifest.get('environment', {})
    if environment.get('target') != target or environment.get('configuration') != configuration:
        fail('cache target/configuration mismatch')
    for key in ('sdkTreeSha256', 'swiftcSha256', 'swiftResourceTreeSha256'):
        if not isinstance(environment.get(key), str) or not HEX.fullmatch(environment[key]):
            fail('cache environment.%s must be lowercase SHA256' % key)
    if not isinstance(environment.get('swiftVersion'), str) or not environment['swiftVersion'].strip():
        fail('cache environment.swiftVersion is required')
    files = manifest.get('files')
    if not isinstance(files, dict) or not files:
        fail('cache files must be a nonempty path-to-SHA256 map')
    verified = {}
    for relative, expected in files.items():
        file = inside(root, relative)
        if not isinstance(expected, str) or not HEX.fullmatch(expected) or sha256(file) != expected:
            fail('cache artifact hash mismatch: %s' % relative)
        verified[relative] = file
    def checked_directory(relative):
        directory = inside(root, relative, directory=True)
        count = 0
        for base, dirs, names in os.walk(directory, followlinks=False):
            for name in dirs + names:
                item = Path(base) / name
                if item.is_symlink():
                    fail('cache include-directory symlink: %s' % item)
            for name in names:
                item = Path(base) / name
                key = item.relative_to(root).as_posix()
                if key not in verified:
                    fail('unhashed file on cache include path: %s' % key)
                count += 1
        if not count:
            fail('empty cache include path: %s' % relative)
        return str(directory)
    resolved = {}
    targets = manifest.get('targets', {})
    for item in selected:
        name = item['target']
        config = targets.get(name)
        if not isinstance(config, dict):
            fail('cache lacks target dependency closure: %s' % name)
        if config.get('products') != item['products']:
            fail('%s: direct package products differ from actual Xcode membership' % name)
        allowed = {'products', 'moduleSearchPaths', 'includePaths', 'frameworkSearchPaths', 'linkInputs', 'frameworks', 'libraries'}
        if set(config) - allowed:
            fail('%s: unsupported cache target fields: %s' % (name, sorted(set(config) - allowed)))
        result = {}
        for key in ('moduleSearchPaths', 'includePaths', 'frameworkSearchPaths'):
            values = config.get(key, [])
            if not isinstance(values, list):
                fail('%s.%s must be an array' % (name, key))
            result[key] = [checked_directory(value) for value in values]
        for product in item['products']:
            found = any((Path(directory) / (product + suffix)).exists()
                        for directory in result['moduleSearchPaths']
                        for suffix in ('.swiftmodule', '.swiftinterface'))
            if not found:
                fail('%s: no prepared Swift module for product %s' % (name, product))
        inputs = config.get('linkInputs')
        if not isinstance(inputs, list) or not inputs:
            fail('%s: explicit full transitive linkInputs required' % name)
        result['linkInputs'] = []
        for relative in inputs:
            if relative not in verified or verified[relative].suffix not in ('.a', '.o'):
                fail('%s: linkInputs accept only hashed .a/.o files, never prebaked workers' % name)
            file = verified[relative]
            with file.open('rb') as stream:
                header = stream.read(16)
            if file.suffix == '.a':
                if not header.startswith(b'!<arch>\n'):
                    fail('%s: archive link input has no ar header: %s' % (name, relative))
            elif len(header) != 16 or header[:4] != b'\xcf\xfa\xed\xfe' or struct.unpack('<I', header[12:16])[0] != 1:
                fail('%s: .o link input must be Mach-O MH_OBJECT: %s' % (name, relative))
            result['linkInputs'].append(str(file))
        for key in ('frameworks', 'libraries'):
            values = config.get(key, [])
            if not isinstance(values, list) or any(not isinstance(value, str) or not NAME.fullmatch(value) for value in values):
                fail('%s.%s must contain simple library/framework names' % (name, key))
            result[key] = values
        resolved[name] = result
    return manifest, resolved


def commands(selected, vendor, swiftc, sdk, resources, output, configuration, target, cached=None):
    result = []
    for item in selected:
        name = item['target']
        deps = (cached or {}).get(name, {})
        destination = output / item['destination']
        args = [str(swiftc), '-emit-executable', '-module-name', 'MinisDevKit_' + name,
                '-swift-version', '5', '-target', target, '-sdk', str(sdk),
                '-resource-dir', str(resources), '-module-cache-path', str(output / '.module-cache'),
                '-enable-upcoming-feature', 'ConciseMagicFile', '-g',
                '-file-prefix-map', str(vendor) + '=DevKit/Apelin',
                '-I', str(vendor / 'Shared/XPCShim')]
        if name == 'Apelind':
            args += ['-I', str(vendor / 'Apelind/Vendor/IrisinExternalClient/CIrisinExternalXPC')]
        if configuration == 'Debug':
            args += ['-Onone', '-D', 'DEBUG']
        else:
            args += ['-O', '-whole-module-optimization']
        for key, flag in (('moduleSearchPaths', '-I'), ('includePaths', '-I'), ('frameworkSearchPaths', '-F')):
            for directory in deps.get(key, []):
                args += [flag, directory]
        args += item['sources']
        args += deps.get('linkInputs', [])
        for framework in deps.get('frameworks', []):
            args += ['-framework', framework]
        for library in deps.get('libraries', []):
            args += ['-l' + library]
        args += ['-Xlinker', '-rpath', '-Xlinker', '@executable_path']
        if name == 'Apelind':
            # Runtime dylibs/bundles are shared with workers one level below
            # the daemon. A daemon's @executable_path alone cannot find them.
            args += ['-Xlinker', '-rpath', '-Xlinker', '@executable_path/zengniu-minis-devkit']
        args += ['-Xlinker', '-no_adhoc_codesign', '-o', str(destination)]
        result.append(dict(item, argv=args, output=str(destination), dependenciesResolved=cached is not None))
    return result


def macho_executable(path, expected_cpu=0x0100000c):
    with path.open('rb') as stream:
        header = stream.read(32)
    if len(header) < 32 or header[:4] != b'\xcf\xfa\xed\xfe':
        fail('compiler output is not a thin little-endian 64-bit Mach-O: %s' % path)
    _, cpu, subtype, kind = struct.unpack('<IIII', header[:16])
    if cpu != expected_cpu or kind != 2:
        fail('compiler output must be arm64 MH_EXECUTE: %s (cpu=%x type=%s)' % (path, cpu, kind))


def source_inputs(root, vendor, selected):
    paths = {Path(path) for item in selected for path in item['sources']}
    paths.update(vendor / relative for relative in (
        'Apelin.xcodeproj/project.pbxproj', 'Configuration/Base.xcconfig',
        'Configuration/Release.xcconfig', 'Configuration/Development.xcconfig',
        'Shared/XPCShim/module.modulemap', 'Shared/XPCShim/shim.h',
        'Apelind/Vendor/IrisinExternalClient/CIrisinExternalXPC/module.modulemap',
        'Apelind/Vendor/IrisinExternalClient/CIrisinExternalXPC/shim.h'))
    paths.update(root / relative for relative in ('tools/devkit-build.py', 'tools/devkit-dyld.py'))
    return [{'path': path.relative_to(root).as_posix(), 'sha256': sha256(path)}
            for path in sorted(paths)]


def write_report(path, report):
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + '.tmp-%s' % os.getpid())
    try:
        temporary.write_text(json.dumps(report, indent=2) + '\n')
        temporary.replace(path)
    finally:
        if temporary.exists():
            temporary.unlink()


def runtime_copies(manifest, root):
    """Only explicit hashed resource bundles/dylibs; never final worker binaries."""
    result, names = [], set()
    for entry in manifest.get('runtimeCopies', []):
        if not isinstance(entry, dict) or set(entry) != {'path', 'destination'}:
            fail('runtimeCopies entries require exactly path and destination')
        destination = entry['destination']
        if not isinstance(destination, str) or not re.fullmatch(r'[A-Za-z0-9_.-]+\.(?:bundle|dylib)', destination):
            fail('runtimeCopies destination must be a flat .bundle or .dylib name')
        if destination in names:
            fail('duplicate runtime copy: %s' % destination)
        names.add(destination)
        directory = destination.endswith('.bundle')
        source = inside(root, entry['path'], directory=directory)
        members = list(source.rglob('*')) if directory else [source]
        for member in members:
            if member.is_symlink():
                fail('runtime copy symlink refused: %s' % member)
            if member.is_file():
                relative = member.relative_to(root).as_posix()
                if relative not in manifest['files'] or sha256(member) != manifest['files'][relative]:
                    fail('unhashed or changed runtime copy: %s' % relative)
        if not directory:
            with source.open('rb') as stream:
                header = stream.read(16)
            if len(header) != 16 or header[:4] != b'\xcf\xfa\xed\xfe' or struct.unpack('<I', header[12:16])[0] != 6:
                fail('runtime library must be a thin MH_DYLIB, never a renamed worker')
        result.append((source, destination))
    return result


def audit_dyld(root, install_prefix='', minimum_ios='15.0'):
    path = Path(__file__).with_name('devkit-dyld.py')
    spec = importlib.util.spec_from_file_location('devkit_payload_dyld', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    try:
        return module.audit_payload(root, install_prefix, minimum_ios)
    except (ValueError, OSError) as exc:
        fail('Packaged dyld path closure failed: ' + str(exc))


def run_build(plan, manifest, swiftc, sdk, resources, output, root, vendor, selected, report, copies, cache_root):
    environment = manifest['environment']
    if not swiftc.is_file() or not os.access(swiftc, os.X_OK):
        fail('swiftc is not executable: %s' % swiftc)
    if sha256(swiftc) != environment['swiftcSha256']:
        fail('swiftc hash mismatch; cache was built by a different compiler')
    if tree_sha256(sdk) != environment['sdkTreeSha256']:
        fail('SDK tree hash mismatch')
    if tree_sha256(resources) != environment['swiftResourceTreeSha256']:
        fail('Swift resource tree hash mismatch')
    env = dict(os.environ)
    for key in ('SWIFT_EXEC', 'SWIFT_DRIVER_SWIFT_FRONTEND_EXEC', 'LD_PRELOAD', 'DYLD_INSERT_LIBRARIES',
                'CPATH', 'C_INCLUDE_PATH', 'CPLUS_INCLUDE_PATH', 'LIBRARY_PATH', 'SDKROOT'):
        env.pop(key, None)
    env['SDKROOT'] = str(sdk)
    env['PATH'] = str(swiftc.parent) + os.pathsep + env.get('PATH', '')
    version = subprocess.run([str(swiftc), '--version'], env=env, check=True,
                             text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT).stdout.strip()
    if version != environment['swiftVersion'].strip():
        fail('swiftc --version differs from cache environment.swiftVersion')
    # Never let an old/partially built worker masquerade as this run's output.
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists():
        fail('build output already exists; choose a new --output (no stale-output fallback)')
    with tempfile.TemporaryDirectory(prefix='.devkit-build-', dir=output.parent) as temporary:
        staging = Path(temporary)
        receipts = []
        for item in plan:
            final = Path(item['output'])
            staged = staging / final.relative_to(output)
            staged.parent.mkdir(parents=True, exist_ok=True)
            args = [arg.replace(str(output) + '/', str(staging) + '/') for arg in item['argv']]
            completed = subprocess.run(args, env=env, check=False)
            if completed.returncode:
                fail('%s: swiftc failed with status %s; no output set published' % (item['target'], completed.returncode))
            if not staged.is_file():
                fail('%s: swiftc returned success without an output file' % item['target'])
            macho_executable(staged)
            receipts.append({'target': item['target'], 'destination': item['destination'],
                             'path': str(final), 'sha256': sha256(staged)})
        for source, destination in copies:
            destination = str(Path('usr/libexec/zengniu-minis-devkit') / destination)
            staged = staging / destination
            staged.parent.mkdir(parents=True, exist_ok=True)
            if source.is_dir():
                shutil.copytree(source, staged)
                for path in sorted(staged.rglob('*')):
                    if path.is_file():
                        receipts.append({'path': str(output / path.relative_to(staging)), 'sha256': sha256(path), 'kind': 'resource'})
            else:
                shutil.copyfile(source, staged)
                receipts.append({'path': str(output / destination), 'sha256': sha256(staged), 'kind': 'runtimeLibrary'})
        minimum_ios = report['target'].split('ios', 1)[1]
        report['dyldAudit'] = audit_dyld(staging, minimum_ios=minimum_ios)
        if tree_sha256(vendor) != manifest['provenance']['sourceTreeSha256']:
            fail('vendor source changed during compilation; no output published')
        if source_inputs(root, vendor, selected) != report['sourceInputs']:
            fail('chosen source inputs changed during compilation')
        for relative, expected in manifest['files'].items():
            file = cache_root / relative
            if sha256(file) != expected:
                fail('dependency cache changed during compilation: %s' % relative)
        shutil.rmtree(staging / '.module-cache', ignore_errors=True)
        # Publish no success report until every real source command and hash check passed.
        staging.rename(output)
    return receipts


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument('--plan', action='store_true', help='print source inventory and argv, never compile')
    action.add_argument('--build', action='store_true', help='validate offline cache and compile all six source targets')
    action.add_argument('--describe-inputs', action='store_true', help='hash vendor/SDK/compiler/resource inputs for cache preparation')
    parser.add_argument('--root', type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument('--cache', type=Path, help='offline dependency cache JSON; paths are relative to this file')
    parser.add_argument('--swiftc', type=Path)
    parser.add_argument('--sdk', type=Path)
    parser.add_argument('--resource-dir', type=Path)
    parser.add_argument('--output', type=Path)
    parser.add_argument('--report', type=Path, help='build report JSON (default: OUTPUT.report.json, outside product directory)')
    parser.add_argument('--configuration', choices=('Debug', 'Release'), default='Release')
    parser.add_argument('--target', default='arm64-apple-ios15.0')
    args = parser.parse_args(argv)
    output = (args.output or args.root / 'build/devkit-native').absolute()
    report_path = (args.report or output.with_name(output.name + '.report.json')).absolute()
    report = {'schemaVersion': 1, 'buildAttempted': bool(args.build), 'compilationSucceeded': False,
              'configuration': args.configuration, 'target': args.target, 'sourceInputs': [],
              'outputs': [], 'blockers': [], 'signed': False, 'installed': False}
    may_report = False
    try:
        root = args.root.resolve(strict=True)
        vendor = root / 'DevKit/Apelin'
        if not re.fullmatch(r'arm64-apple-ios(?:15|16|17|18|26|27)(?:\.[0-9]+){1,2}', args.target):
            fail('unsupported target: require an arm64 iOS device target >= 15.0, not Simulator/macOS')
        swiftc = args.swiftc or Path(os.environ.get('APELIN_TOOLCHAIN_BIN', '/APELIN_TOOLCHAIN_BIN_REQUIRED')) / 'swiftc'
        swiftc = swiftc.absolute()  # Preserve bin location when swiftc is a driver symlink.
        sdk = (args.sdk or Path(os.environ.get('SDKROOT', '/SDKROOT_REQUIRED'))).resolve()
        resources = (args.resource_dir or swiftc.parent.parent / 'lib/swift').resolve()
        # Source/cache trees are read-only inputs: output/report may not overlap them.
        for protected in (vendor.resolve(), sdk, resources):
            for candidate in (output, report_path):
                if candidate == protected or candidate in protected.parents or protected in candidate.parents:
                    fail('--output/--report overlaps a protected source/SDK/resource tree')
        if report_path == output or output in report_path.parents:
            fail('--report must live outside the product directory')
        if args.cache:
            protected = args.cache.resolve(strict=True).parent
            for candidate in (output, report_path):
                if candidate == protected or candidate in protected.parents or protected in candidate.parents:
                    fail('--output/--report overlaps dependency cache')
        may_report = True
        if args.build:
            # Invalidate a prior success before validation/compilation begins.
            write_report(report_path, report)
        check_namespace(vendor)
        selected = select_sources(vendor.resolve(), args.configuration)
        source_digest = tree_sha256(vendor)
        report['sourceTreeSha256'] = source_digest
        report['sourceInputs'] = source_inputs(root, vendor, selected)
        manifest, cached, copies = None, None, []
        if args.cache:
            cache = args.cache.resolve(strict=True)
            if output == cache.parent or output in cache.parent.parents or cache.parent in output.parents:
                fail('--output overlaps dependency cache')
            manifest, cached = read_cache(cache, source_digest, selected, args.target, args.configuration)
            copies = runtime_copies(manifest, cache.parent)
            report['cacheManifestSha256'] = sha256(cache)
        if args.describe_inputs:
            if not swiftc.is_file():
                fail('provide the actual device --swiftc for --describe-inputs')
            version = subprocess.run([str(swiftc), '--version'], check=True, text=True,
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT).stdout.strip()
            print(json.dumps({'provenance': {'sourceTreeSha256': source_digest, 'builtFromSource': True,
                              'builder': 'REPLACE WITH REAL DEPENDENCY BUILD PROVENANCE'},
                              'environment': {'target': args.target, 'configuration': args.configuration,
                              'sdkTreeSha256': tree_sha256(sdk), 'swiftcSha256': sha256(swiftc),
                              'swiftResourceTreeSha256': tree_sha256(resources), 'swiftVersion': version}}, indent=2))
            return 0
        plan = commands(selected, vendor, swiftc, sdk, resources, output, args.configuration, args.target, cached)
        if args.plan:
            print(json.dumps({'schemaVersion': 1, 'mode': 'plan', 'sourceTreeSha256': source_digest,
                              'dependenciesResolved': cached is not None,
                              'blockers': [] if cached else ['No offline dependency cache: argv is a source/flag plan, not a runnable link command. Supply --cache.'],
                              'sdkAndCompilerVerified': False, 'targets': plan}, indent=2))
            return 0
        if manifest is None:
            fail('--build requires --cache; no package resolver or prebuilt service fallback exists')
        receipts = run_build(plan, manifest, swiftc, sdk, resources, output, root, vendor, selected, report, copies, cache.parent)
        report.update({'compilationSucceeded': True, 'outputs': receipts, 'blockers': [],
                       'environment': manifest['environment'], 'commandsExecuted': len(plan)})
        write_report(report_path, report)
        print(json.dumps(report, indent=2))
        return 0
    except (BuildError, OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
        report['compilationSucceeded'] = False
        report['outputs'] = []
        report['blockers'] = [str(error)]
        if args.build and may_report:
            try:
                write_report(report_path, report)
            except OSError as report_error:
                print('devkit-build: cannot write failure report: ' + str(report_error), file=sys.stderr)
        print('devkit-build: ' + str(error), file=sys.stderr)
        return 2


if __name__ == '__main__':
    raise SystemExit(main())
