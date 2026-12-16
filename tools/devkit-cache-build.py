#!/usr/bin/env python3
"""Prepare source-built offline SwiftPM dependency caches for isolated DevKit.
No Xcode, SDK download, package network fetch, signing, or final worker fallback.
Only --build runs SwiftPM. --plan writes nothing and reports known blockers.
"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

PRODUCT_PACKAGE = {
    'ApelinCore': 'ApelinKit', 'ApelinProtocol': 'ApelinKit',
    'ApelinEnvironment': 'ApelinKit', 'ApelinGit': 'ApelinKit',
    'ApelinBuild': 'ApelinKit', 'ApelinProject': 'ApelinKit',
    'ApelinToolHost': 'ApelinToolHost', 'ApelinToolCore': 'ApelinToolHost',
    'ApelinAgentWorker': 'ApelinAgent',
    'ApelinDiagnosticsWorker': 'ApelinDiagnostics', 'ApelinLogReaderWorker': 'ApelinDiagnostics',
}
URL_PACKAGE = re.compile(r'\.package\s*\(\s*url\s*:\s*"([^"]+)"', re.S)
BINARY = re.compile(r'\.binaryTarget\s*\(')
NAME = re.compile(r'^[A-Za-z0-9_.-]+$')


class CacheError(ValueError):
    pass


def error(message):
    raise CacheError(message)


def driver_module():
    path = Path(__file__).with_name('devkit-build.py')
    spec = importlib.util.spec_from_file_location('devkit_cache_consumer', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


D = driver_module()


def run(argv, cwd=None, env=None):
    result = subprocess.run([str(value) for value in argv], cwd=cwd, env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if result.returncode:
        error('command failed (%s): %s\n%s' % (result.returncode, ' '.join(map(str, argv)), result.stdout[-18000:]))
    return result.stdout.strip()


def load_catalog(path):
    """Trusted, immutable local Git mirrors/checkouts only; no remote fetching."""
    if not path:
        return {}, ['No --sources catalog: remote package source graph is unavailable offline.']
    data = json.loads(path.read_text())
    if data.get('schemaVersion') != 1 or not isinstance(data.get('packages'), list):
        error('source catalog needs schemaVersion:1 and packages array')
    sources, blockers = {}, []
    for item in data['packages']:
        for key in ('url', 'path', 'revision', 'treeSha256'):
            if not isinstance(item.get(key), str) or not item[key]:
                error('source catalog package lacks ' + key)
        if item['url'] in sources:
            error('duplicate source URL: ' + item['url'])
        source = Path(item['path'])
        if not source.is_absolute():
            source = path.parent / source
        source = source.resolve(strict=True)
        if not (source / 'Package.swift').is_file():
            error('no Package.swift in source catalog checkout: ' + str(source))
        if not re.fullmatch('[0-9a-f]{40}', item['revision']):
            error('catalog revision must be a full Git commit')
        if not re.fullmatch('[0-9a-f]{64}', item['treeSha256']):
            error('catalog treeSha256 must be a lowercase SHA256')
        # The catalog tree excludes .git, as Git metadata is verified separately.
        if source_tree_hash(source) != item['treeSha256']:
            error('catalog source tree hash mismatch: ' + str(source))
        if run(['git', '-C', source, 'rev-parse', 'HEAD']) != item['revision']:
            error('catalog checkout HEAD differs from revision: ' + str(source))
        if run(['git', '-C', source, 'status', '--porcelain', '--untracked-files=all']):
            error('catalog checkout must be clean, including untracked source files: ' + str(source))
        sources[item['url']] = dict(item, absolutePath=str(source))
    return sources, blockers


def source_tree_hash(root):
    """D.tree_sha256 record format, excluding only the root .git entry."""
    records = []
    root = Path(root).resolve(strict=True)
    for base, dirs, files in os.walk(root, followlinks=False):
        if Path(base) == root:
            dirs[:] = [name for name in dirs if name != '.git']
            files = [name for name in files if name != '.git']
        for name in dirs + files:
            path = Path(base) / name
            relative = path.relative_to(root).as_posix()
            if path.is_symlink():
                try:
                    path.resolve(strict=True).relative_to(root)
                except (OSError, ValueError):
                    error('source checkout symlink escapes tree: ' + str(path))
                records.append(('L', relative, os.readlink(path)))
            elif path.is_file():
                records.append(('F', relative, D.sha256(path)))
            elif not path.is_dir():
                error('source checkout contains special file: ' + str(path))
    digest = hashlib.sha256()
    for kind, path, content in sorted(records, key=lambda value: value[1]):
        digest.update((kind + '\0' + path + '\0' + content + '\n').encode())
    return digest.hexdigest()


def inspect_graph(vendor, sources):
    """Conservative literal-manifest check: never silently accept binary targets."""
    blockers, urls = [], set()
    manifests = list((vendor / 'Packages').glob('*/Package.swift'))
    manifests = [path for path in manifests if path.parent.name != 'Runestone']
    manifests += [path for item in sources.values() for path in Path(item['absolutePath']).glob('Package*.swift')]
    for path in manifests:
        text = path.read_text()
        if BINARY.search(text):
            blockers.append('Binary SwiftPM target requires an independently reviewed source port; not fetched or relabeled as source-built: ' + str(path))
        if '.macro(' in text or '.plugin(' in text:
            blockers.append('Compiler/build plugin requires explicit on-device host support; automatic plugins are unsupported: ' + str(path))
        urls.update(URL_PACKAGE.findall(text))
        # Package.swift is executable code; computed manifests cannot be proven offline.
        literal_count = len(URL_PACKAGE.findall(text))
        if len(re.findall(r'\.package\s*\(\s*url\s*:', text)) != literal_count:
            blockers.append('Computed package URL needs an explicit source port: ' + str(path))
    for url in sorted(urls):
        if url not in sources:
            blockers.append('Missing pinned local Git source mirror: ' + url)
    return sorted(set(blockers)), sorted(urls)


def wrapper_text(vendor, selected):
    packages = sorted({PRODUCT_PACKAGE[product] for item in selected for product in item['products']})
    dependencies = ',\n'.join('        .package(path: %s)' % json.dumps(str(vendor / 'Packages' / package)) for package in packages)
    products, targets = [], []
    for item in selected:
        name = 'DevKitCache_' + item['target']
        products.append('        .library(name: "%s", type: .static, targets: ["%s"])' % (name, name))
        deps = ', '.join('.product(name: "%s", package: "%s")' % (product, PRODUCT_PACKAGE[product]) for product in item['products'])
        targets.append('        .target(name: "%s", dependencies: [%s])' % (name, deps))
    return '// swift-tools-version: 5.9\nimport PackageDescription\nlet package = Package(\n    name: "MinisDevKitDependencyCache",\n    platforms: [.iOS(.v16)],\n    products: [\n' + ',\n'.join(products) + '\n    ],\n    dependencies: [\n' + dependencies + '\n    ],\n    targets: [\n' + ',\n'.join(targets) + '\n    ]\n)\n'


def swift_commands(swift, wrapper, scratch, sdk, target, configuration, selected):
    common = [str(swift), 'build', '--package-path', str(wrapper), '--scratch-path', str(scratch),
              '--triple', target, '--sdk', str(sdk), '--configuration', configuration.lower(),
              '--disable-automatic-resolution', '-Xswiftc', '-enable-upcoming-feature', '-Xswiftc', 'ConciseMagicFile']
    return [common + ['--product', 'DevKitCache_' + item['target']] for item in selected], common + ['--show-bin-path']


def discover_artifacts(work, bin_path, selected):
    """Export only the six explicit static products; never flatten random .a files."""
    bin_path = bin_path.resolve(strict=True)
    try:
        bin_path.relative_to(work)
    except ValueError:
        error('SwiftPM bin path is outside owned cache workspace')
    modules = bin_path / 'Modules'
    if not modules.is_dir():
        error('SwiftPM has no Modules directory; this SwiftPM output layout is unsupported')
    target_records = {}
    includes = []
    for path in sorted(bin_path.glob('*.build/module.modulemap')):
        text = path.read_text()
        for header in re.findall(r'(?:header|umbrella)\s+"([^"]+)"', text):
            if Path(header).is_absolute():
                error('absolute header in generated modulemap requires a relocatable source port: ' + str(path))
            try:
                resolved_header = (path.parent / header).resolve(strict=True)
                resolved_header.relative_to(path.parent)
            except (OSError, ValueError):
                error('modulemap header is missing or outside its hashed include directory: ' + str(path))
        includes.append(path.parent.relative_to(work).as_posix())
    # Binary/framework artifacts are not silently guessed or aggregated.
    if list(bin_path.glob('*.framework')) or list(bin_path.glob('*.xcframework')):
        error('SwiftPM selected binary framework artifacts; explicit source port/link recipe is required')
    for item in selected:
        archive = bin_path / ('libDevKitCache_' + item['target'] + '.a')
        if not archive.is_file():
            error('missing actual static aggregation product: ' + str(archive))
        with archive.open('rb') as stream:
            if stream.read(8) != b'!<arch>\n':
                error('aggregation output is not an ar archive: ' + str(archive))
        target_records[item['target']] = {
            'products': item['products'], 'moduleSearchPaths': [modules.relative_to(work).as_posix()],
            'includePaths': includes, 'frameworkSearchPaths': [],
            'linkInputs': [archive.relative_to(work).as_posix()], 'frameworks': [], 'libraries': []}
    bundles = []
    for path in sorted(bin_path.glob('*.bundle')):
        bundles.append({'path': path.relative_to(work).as_posix(), 'destination': path.name})
    return target_records, bundles


def record_files(work, targets, bundles):
    """Hash the exact consumer search/link/runtime closure, including include headers."""
    files = {}
    paths = set()
    for target in targets.values():
        paths.update(target['moduleSearchPaths'] + target['includePaths'] + target['frameworkSearchPaths'] + target['linkInputs'])
    paths.update(bundle['path'] for bundle in bundles)
    for relative in sorted(paths):
        path = work / relative
        members = [path] if path.is_file() else list(path.rglob('*'))
        for member in members:
            if member.is_symlink():
                error('unexportable SwiftPM symlink in cache inputs: ' + str(member))
            if member.is_file():
                files[member.relative_to(work).as_posix()] = D.sha256(member)
    return dict(sorted(files.items()))


def enforce_pins(vendor, sources):
    lock = vendor / 'Apelin.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved'
    data = json.loads(lock.read_text())
    pins = data.get('pins', data.get('object', {}).get('pins', []))
    by_url = {pin.get('location', pin.get('repositoryURL', '')).rstrip('/').removesuffix('.git'): pin for pin in pins}
    for url, item in sources.items():
        key = url.rstrip('/').removesuffix('.git')
        pin = by_url.get(key)
        if pin and pin.get('state', {}).get('revision') != item['revision']:
            error('catalog revision differs from vendored Xcode Package.resolved: ' + url)
    return lock


def build_cache(args, root, vendor, work, sources, selected, swift, sdk, resource_dir, link_recipe):
    swiftc = Path(args.swiftc or swift.parent / 'swiftc').absolute()
    if not swift.is_file() or not os.access(swift, os.X_OK):
        error('Apelin swift driver is absent; CLT swiftc alone does not supply SwiftPM: ' + str(swift))
    if not swiftc.is_file() or not os.access(swiftc, os.X_OK):
        error('missing executable device swiftc: ' + str(swiftc))
    # Require actual SwiftPM before creating a workspace or claiming preparation.
    help_text = run([swift, 'build', '--help'])
    for flag in ('--triple', '--sdk', '--scratch-path', '--disable-automatic-resolution', '--show-bin-path'):
        if flag not in help_text:
            error('installed SwiftPM lacks required option ' + flag + '; swiftc-only toolchains cannot prepare this graph')
    version = run([swiftc, '--version'])
    if 'Apple Swift' not in version and 'Swift version' not in version:
        error('unrecognized Swift compiler version: ' + version)
    if not (sdk / 'SDKSettings.plist').is_file():
        error('not a complete iPhoneOS SDK: SDKSettings.plist is missing')
    source_hash = D.tree_sha256(vendor)
    sdk_hash = D.tree_sha256(sdk)
    resource_hash = D.tree_sha256(resource_dir)
    if work.exists():
        error('--work must not exist; stale/prebuilt outputs are never accepted')
    work.mkdir(parents=True)
    wrapper = work / 'Package'
    wrapper.mkdir()
    (wrapper / 'Package.swift').write_text(wrapper_text(vendor, selected))
    for item in selected:
        target = 'DevKitCache_' + item['target']
        folder = wrapper / 'Sources' / target
        folder.mkdir(parents=True)
        # Dependencies are explicit package products. No final daemon/worker source.
        (folder / 'CacheAnchor.swift').write_text('public enum ' + target + 'Anchor {}\n')
    lock = enforce_pins(vendor, sources)
    # Seed the wrapper's resolved file with the reviewed graph; offline resolution
    # may update originHash only. All repositories remain local file mirrors.
    shutil.copyfile(lock, wrapper / 'Package.resolved')
    env = dict(os.environ)
    env['PATH'] = str(swift.parent) + os.pathsep + env.get('PATH', '')
    env['SWIFT_EXEC'] = str(swiftc)
    env['SDKROOT'] = str(sdk)
    env['GIT_ALLOW_PROTOCOL'] = 'file'
    env['GIT_TERMINAL_PROMPT'] = '0'
    for url, item in sources.items():
        run([swift, 'package', '--package-path', wrapper, 'config', 'set-mirror',
             '--original-url', url, '--mirror-url', Path(item['absolutePath']).as_uri()], env=env)
    # Resolution only clones local verified Git mirrors. Binary targets/plugins
    # were rejected before running SwiftPM; this is not a general network sandbox.
    run([swift, 'package', '--package-path', wrapper, '--scratch-path', work / '.build', 'resolve'], env=env)
    resolved = json.loads((wrapper / 'Package.resolved').read_text())
    allowed_revisions = {item['revision'] for item in sources.values()}
    for pin in resolved.get('pins', []):
        if pin['state']['revision'] not in allowed_revisions:
            error('SwiftPM resolved an unreviewed source revision: ' + pin.get('identity', '?'))
    commands, show = swift_commands(swift, wrapper, work / '.build', sdk, args.target, args.configuration, selected)
    for command in commands:
        run(command, env=env)
    bin_path = Path(run(show, env=env).splitlines()[-1])
    targets, bundles = discover_artifacts(work, bin_path, selected)
    for item in selected:
        name = item['target']
        recipe = link_recipe.get(name, {})
        if set(recipe) - {'frameworks', 'libraries'}:
            error('link recipe only permits explicit frameworks/libraries for ' + name)
        for field in ('frameworks', 'libraries'):
            values = recipe.get(field, [])
            if not isinstance(values, list) or any(not isinstance(v, str) or not re.fullmatch('[A-Za-z_][A-Za-z0-9_]*', v) for v in values):
                error('invalid link recipe ' + field)
            targets[name][field] = values
    # Test the actual exported static dependency closure. Success of a SwiftPM
    # archive alone does NOT prove all transitive static/binary code is included.
    probes = work / 'probes'
    probes.mkdir()
    for item in selected:
        name = item['target']
        source = probes / (name + '.swift')
        source.write_text('\n'.join('import ' + product for product in item['products']) + '\nprint("dependency closure probe")\n')
        target = targets[name]
        command = [str(swiftc), '-swift-version', '5', '-target', args.target, '-sdk', str(sdk),
                   '-resource-dir', str(resource_dir), '-I', str(vendor / 'Shared/XPCShim'),
                   '-I', str(vendor / 'Apelind/Vendor/IrisinExternalClient/CIrisinExternalXPC')]
        for field, flag in (('moduleSearchPaths', '-I'), ('includePaths', '-I'), ('frameworkSearchPaths', '-F')):
            for relative in target[field]:
                command += [flag, str(work / relative)]
        command += [str(source)]
        # Force every aggregation member into the probe link so unreferenced
        # package code cannot hide an incomplete native transitive dependency.
        for relative in target['linkInputs']:
            command += ['-Xlinker', '-force_load', '-Xlinker', str(work / relative)]
        for framework in target['frameworks']:
            command += ['-framework', framework]
        command += ['-l' + library for library in target['libraries']]
        command += ['-Xlinker', '-no_adhoc_codesign', '-o', str(probes / name)]
        run(command, env=env)
        D.macho_executable(probes / name)
    # Only the dependency archives/modules/bundles are exported. Probes are not
    # engine services and can never be used as a fallback worker.
    shutil.rmtree(probes)
    if D.tree_sha256(vendor) != source_hash:
        error('isolated source tree changed while building dependencies')
    for item in sources.values():
        if source_tree_hash(item['absolutePath']) != item['treeSha256']:
            error('dependency checkout changed while building: ' + item['url'])
    manifest = {'schemaVersion': 1,
        'provenance': {'sourceTreeSha256': source_hash, 'builtFromSource': True,
                      'builder': 'devkit-cache-build.py: local pinned Git mirrors + six real SwiftPM static products + force-load device links',
                      'sourcePackages': list(sources.values()), 'recipeSha256': D.sha256(Path(__file__)),
                      'resolvedSha256': D.sha256(wrapper / 'Package.resolved')},
        'environment': {'target': args.target, 'configuration': args.configuration,
                        'sdkTreeSha256': sdk_hash, 'swiftcSha256': D.sha256(swiftc),
                        'swiftResourceTreeSha256': resource_hash, 'swiftVersion': version},
        'files': record_files(work, targets, bundles), 'targets': targets, 'runtimeCopies': bundles}
    candidate = work / 'cache.pending.json'
    candidate.write_text(json.dumps(manifest, indent=2) + '\n')
    # Verify compatibility with the actual consumer before publishing cache.json.
    D.read_cache(candidate, source_hash, selected, args.target, args.configuration)
    D.runtime_copies(manifest, work)
    candidate.rename(work / 'cache.json')
    return {'schemaVersion': 1, 'cacheProduced': True, 'engineCompiled': False,
            'cache': str(work / 'cache.json'), 'sha256': D.sha256(work / 'cache.json'),
            'productsBuilt': len(commands), 'closureProbesLinked': len(selected)}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--plan', action='store_true')
    mode.add_argument('--build', action='store_true')
    parser.add_argument('--root', type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument('--sources', type=Path, help='reviewed local source Git-mirror catalog JSON')
    parser.add_argument('--work', type=Path, help='new persistent cache workspace outside vendor/SDK/source checkouts')
    parser.add_argument('--swift', type=Path)
    parser.add_argument('--swiftc', type=Path)
    parser.add_argument('--sdk', type=Path)
    parser.add_argument('--resource-dir', type=Path)
    parser.add_argument('--link-recipe', type=Path, help='optional target -> frameworks/libraries JSON')
    parser.add_argument('--configuration', choices=['Release', 'Debug'], default='Release')
    parser.add_argument('--target', default='arm64-apple-ios16.0')
    args = parser.parse_args(argv)
    try:
        if not re.fullmatch(r'arm64-apple-ios(?:16|17|18|26|27)(?:\.[0-9]+){1,2}', args.target):
            error('only reviewed arm64 iPhoneOS device targets are supported')
        root = args.root.resolve(strict=True)
        vendor = root / 'DevKit/Apelin'
        D.check_namespace(vendor)
        selected = D.select_sources(vendor, args.configuration)
        work = (args.work or root / 'build/devkit-dependency-cache').absolute()
        swift = (args.swift or Path(os.environ.get('APELIN_TOOLCHAIN_BIN', '/APELIN_TOOLCHAIN_BIN_REQUIRED')) / 'swift').absolute()
        sdk = (args.sdk or Path(os.environ.get('SDKROOT', '/SDKROOT_REQUIRED'))).resolve()
        resources = (args.resource_dir or swift.parent.parent / 'lib/swift').resolve()
        sources, blockers = load_catalog(args.sources.resolve() if args.sources else None)
        graph_blockers, urls = inspect_graph(vendor, sources)
        blockers += graph_blockers
        for protected in [vendor, sdk, resources] + [Path(item['absolutePath']) for item in sources.values()]:
            if work == protected or work in protected.parents or protected in work.parents:
                error('cache workspace overlaps read-only source/SDK/toolchain input')
        commands, show = swift_commands(swift, work / 'Package', work / '.build', sdk, args.target, args.configuration, selected)
        if args.plan:
            print(json.dumps({'schemaVersion': 1, 'mode': 'plan', 'cacheProduced': False,
                'engineCompiled': False, 'blockers': blockers, 'requiredSourceURLs': urls,
                'sourceProducts': [{'target': item['target'], 'products': item['products']} for item in selected],
                'wrapperPackageSwift': wrapper_text(vendor, selected), 'buildCommands': commands,
                'showBinPathCommand': show, 'swiftPMVerified': False}, indent=2))
            return 0
        if blockers:
            error('source dependency preparation blocked:\n- ' + '\n- '.join(blockers))
        recipe = json.loads(args.link_recipe.read_text()) if args.link_recipe else {}
        print(json.dumps(build_cache(args, root, vendor, work, sources, selected, swift, sdk, resources, recipe), indent=2))
        return 0
    except (CacheError, D.BuildError, OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError) as exc:
        print(json.dumps({'schemaVersion': 1, 'cacheProduced': False, 'engineCompiled': False, 'blockers': [str(exc)]}), file=sys.stderr)
        return 2


if __name__ == '__main__':
    raise SystemExit(main())
