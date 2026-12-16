#!/usr/bin/env python3
"""Read-only main-app SwiftPM pin/catalog gate; never resolves or executes manifests.
A literal manifest scan is evidence, not SwiftPM evaluation or a build recipe.
"""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
PROJECT = 'src/ios/Minis.xcodeproj/project.pbxproj'
APP_LOCK = 'src/ios/Minis.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved'
REVISION = r'(?:[0-9a-f]{40}|[0-9a-f]{64})'
MAX_MANIFEST = 1024 * 1024


class CatalogError(ValueError):
    pass


def need(value, message):
    if not value:
        raise CatalogError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':'), ensure_ascii=False).encode()


def identity(location):
    path = urllib.parse.urlsplit(location).path.rstrip('/')
    return path.rsplit('/', 1)[-1].removesuffix('.git').lower()


def repository(location):
    u = urllib.parse.urlsplit(location)
    need(u.scheme == 'https' and u.hostname and not u.username and not u.password
         and not u.query and not u.fragment, 'expected credential-free HTTPS repository: ' + location)
    return (u.hostname.lower(), u.path.rstrip('/').removesuffix('.git').lower())


def local_path(root, base, text, allowed=None):
    """PBX/sibling ../ is allowed ONLY after containment and symlink checks."""
    need(isinstance(text, str) and text and not Path(text).is_absolute()
         and not any(c in text for c in ('$', '\\', '\x00', '\n')),
         'unsafe local package path: ' + repr(text))
    raw = base / text
    resolved = raw.resolve()
    bound = (allowed or root).resolve()
    need(resolved != bound and resolved.is_relative_to(bound) and resolved.is_relative_to(root.resolve()),
         'local package escapes allowed root: ' + text)
    # Resolve-normalization must not hide a symlink, even one that stays in root.
    cursor = base
    for part in Path(text).parts:
        cursor = cursor / part
        need(not cursor.is_symlink(), 'symlink local package path: ' + str(cursor))
    need((resolved / 'Package.swift').is_file() and not (resolved / 'Package.swift').is_symlink(),
         'missing/unsafe local Package.swift: ' + str(resolved))
    return resolved


REVIEWED_PORTS = {'icli', 'libarchive.xcframework', 'swift-argument-parser'}


def local_dependency_path(root, base, text):
    """Keep the original vendor boundary; admit only hash-bound reviewed ports."""
    bound = root / 'DevKit/Apelin/Packages'
    resolved = (base / text).resolve()
    if resolved.is_relative_to(bound.resolve()):
        return local_path(root, base, text, bound)
    ports = root / 'deps/local-swift59'
    need(resolved.parent == ports.resolve() and resolved.name in REVIEWED_PORTS,
         'local dependency is not a reviewed source port: ' + text)
    path = local_path(root, base, text, ports)
    lock_path = ports / 'SOURCE-LOCK.json'
    need(lock_path.is_file() and not lock_path.is_symlink(), 'reviewed source-port lock missing')
    lock = json.loads(lock_path.read_text())
    rows = [r for r in lock.get('packages', []) if r.get('name') == path.name]
    need(len(rows) == 1, 'source-port lock lacks unique package: ' + path.name)
    row = rows[0]
    need(re.fullmatch(REVISION, row.get('revision', '')) is not None, 'source-port original revision missing')
    need(re.fullmatch(r'[0-9a-f]{64}', row.get('archive_sha256', '')) is not None, 'source-port archive digest missing')
    records = {r['path']: r['sha256'] for r in row.get('original_files', [])}
    patched = row.get('patched_files', [])
    if isinstance(patched, dict):records.update(patched)
    else:records.update({r['path']: r['patched_sha256'] for r in patched})
    manifest = path / 'Package.swift'
    need(records.get('Package.swift') == sha(manifest.read_bytes()), 'reviewed source-port manifest hash mismatch: ' + path.name)
    return path


def read_lock(path):
    data = json.loads(path.read_text())
    need(data.get('version') in (1, 2, 3), 'unsupported Package.resolved version: ' + str(path))
    rows = data.get('pins') if data['version'] != 1 else data.get('object', {}).get('pins')
    need(isinstance(rows, list), 'lock lacks pins array: ' + str(path))
    result, seen = [], {}
    for row in rows:
        url = row.get('location', row.get('repositoryURL'))
        need(isinstance(url, str), 'lock pin lacks location: ' + str(path))
        repository(url)
        ident = row.get('identity', identity(url))
        need(isinstance(ident, str) and re.fullmatch(r'[a-z0-9_.+-]+', ident)
             and ident == identity(url), 'invalid/noncanonical pin identity: ' + str(ident))
        state = row.get('state', {})
        need(isinstance(state, dict), 'pin state must be an object: ' + ident)
        rev = state.get('revision')
        need(isinstance(rev, str) and re.fullmatch(REVISION, rev), 'pin requires full lowercase Git revision: ' + ident)
        need(row.get('kind', 'remoteSourceControl') == 'remoteSourceControl', 'unsupported lock pin kind: ' + ident)
        for field in ('version', 'branch'):
            need(state.get(field) is None or isinstance(state[field], str), 'invalid pin ' + field)
        need(not (state.get('version') and state.get('branch')), 'pin has version and branch: ' + ident)
        pin = dict(identity=ident, location=url, revision=rev, version=state.get('version'), branch=state.get('branch'))
        need(ident not in seen, 'duplicate identity in lock (even equal entries are ambiguous): ' + ident)
        seen[ident] = pin
        result.append(pin)
    return sorted(result, key=lambda p: p['identity'])


def pin_matches(pin, requirement):
    kind = requirement.get('kind')
    if kind == 'revision':
        return pin['revision'] == requirement.get('revision')
    if kind == 'branch':
        return pin['branch'] == requirement.get('branch')
    if kind == 'exactVersion':
        return pin['version'] == requirement.get('version')
    def version(text):
        # Never implement guessed prerelease/range ordering.
        need(isinstance(text, str) and re.fullmatch(r'\d+\.\d+\.\d+', text), 'unsupported semantic-version comparison: ' + str(text))
        return tuple(map(int, text.split('.')))
    if kind in ('upToNextMajorVersion', 'upToNextMinorVersion', 'versionRange'):
        actual, low = version(pin['version']), version(requirement.get('minimumVersion'))
        high = (low[0] + 1, 0, 0) if kind == 'upToNextMajorVersion' else (low[0], low[1] + 1, 0)
        if kind == 'versionRange':
            high = version(requirement.get('maximumVersion'))
        return low <= actual < high
    raise CatalogError('unsupported PBX requirement kind: ' + str(kind))


def manifest_pin_matches(pin, requirement):
    need(len(requirement) == 1 and all(v is not None for v in requirement.values()),
         'unsupported/computed manifest requirement')
    key, value = next(iter(requirement.items()))
    fields = {'from': ('upToNextMajorVersion', 'minimumVersion'),
              'exact': ('exactVersion', 'version'), 'revision': ('revision', 'revision'),
              'branch': ('branch', 'branch')}
    need(key in fields, 'unsupported manifest requirement: ' + key)
    kind, field = fields[key]
    return pin_matches(pin, {'kind': kind, field: value})


def conflicts(lockfiles):
    groups = {}
    for lock in lockfiles:
        for pin in lock.get('pins', []):
            groups.setdefault(pin['identity'], []).append(dict(pin, lockfile=lock['path'], scope=lock['scope']))
    return [dict(identity=ident, occurrences=rows,
                 policy='do-not-merge-or-upgrade; incompatible pins cannot share one SwiftPM resolution')
            for ident, rows in sorted(groups.items())
            if len({(repository(p['location']), p['revision']) for p in rows}) > 1]


# Tokenize comments away, preserving strings. This deliberately does NOT run Swift.
TOKEN = re.compile(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"|[A-Za-z_][A-Za-z_0-9]*|[^\s]', re.S)


def tokens(text):
    return [m[0] for m in TOKEN.finditer(text) if not m[0].startswith(('//', '/*'))]


def parts(ts, delimiter=','):
    result, start, stack = [], 0, []
    pairs = {')': '(', ']': '[', '}': '{'}
    for i, token in enumerate(ts):
        if token in ('(', '[', '{'):
            stack.append(token)
        elif token in pairs:
            need(stack and stack.pop() == pairs[token], 'unbalanced Swift manifest syntax')
        elif token == delimiter and not stack:
            result.append(ts[start:i]); start = i + 1
    need(not stack, 'unbalanced Swift manifest syntax')
    if ts[start:]:
        result.append(ts[start:])
    return result


def calls(ts, names):
    result = []
    for i in range(len(ts) - 2):
        if ts[i] != '.' or ts[i + 1] not in names or ts[i + 2] != '(':
            continue
        depth, end = 1, i + 3
        while end < len(ts) and depth:
            if ts[end] == '(':
                depth += 1
            elif ts[end] == ')':
                depth -= 1
            end += 1
        need(depth == 0, 'unbalanced Swift manifest call')
        args = {}
        for n, value in enumerate(parts(ts[i + 3:end - 1])):
            if len(value) >= 2 and value[1] == ':':
                args[value[0]] = value[2:]
            else:
                args['_' + str(n)] = value
        result.append((ts[i + 1], args))
    return result


def literal(ts):
    if len(ts or []) == 1 and ts[0].startswith('"') and '\\(' not in ts[0]:
        try:
            return json.loads(ts[0])
        except ValueError:
            pass
    return None


def string_list(ts):
    if not ts or ts[0] != '[' or ts[-1] != ']':
        return None
    values = [literal(p) for p in parts(ts[1:-1])]
    return values if all(x is not None for x in values) else None


def scan_manifest(data):
    text = data.decode('utf-8')
    ts = tokens(text)
    dependencies, limitations, restrictions = [], [], []
    for _, args in calls(ts, {'package'}):
        path, url = literal(args.get('path')), literal(args.get('url'))
        requirement = {key: literal(args[key]) for key in ('from', 'exact', 'revision', 'branch') if key in args}
        if path is not None:
            dependencies.append(dict(kind='local', path=path))
        elif url is not None:
            dependencies.append(dict(kind='remote', identity=identity(url), location=url, requirement=requirement,
                                     requirementTokens={k: v for k, v in args.items() if k not in ('url', 'name')}))
            if not requirement or any(v is None for v in requirement.values()):
                limitations.append('computed/range dependency requirement requires SwiftPM evaluation: ' + url)
        else:
            limitations.append('nonliteral .package declaration')
    for kind, args in calls(ts, {'binaryTarget', 'macro', 'plugin'}):
        row = dict(kind=kind, name=literal(args.get('name')), url=literal(args.get('url')),
                   path=literal(args.get('path')), declaredChecksum=literal(args.get('checksum')),
                   downloaded=False, usableOnDeviceVerified=False)
        row['policy'] = {'binaryTarget': 'artifact-not-downloaded; source-or-verified-device-slice-required',
                         'macro': 'host-executable-and-SwiftSyntax-toolchain-compatibility-required',
                         'plugin': 'plugin-host-execution-and-generated-outputs-not-verified'}[kind]
        restrictions.append(row)
    targets = {}
    for kind, args in calls(ts, {'target', 'executableTarget', 'testTarget', 'macro', 'plugin'}):
        name = literal(args.get('name'))
        if name is None:
            limitations.append('computed target name'); continue
        deps = args.get('dependencies', ['[', ']'])
        simple = string_list(deps)
        targets[name] = dict(kind=kind, localDependencies=simple, hasProductOrComputedDependencies=simple is None)
    products = {}
    for kind, args in calls(ts, {'library', 'executable'}):
        name = literal(args.get('name'))
        if name is not None:
            products[name] = string_list(args.get('targets'))
    if '#if' in text or '#elseif' in text:
        limitations.append('conditional manifest; target platform/toolchain branches not evaluated')
    if re.search(r'\b(?:dependencies|targets|products)\s*\.\s*(?:append|appendContents|insert|remove)', ' '.join(ts)):
        limitations.append('manifest mutates dependency/target/product arrays')
    tool = re.search(r'^\s*//\s*swift-tools-version:\s*([^\s]+)', text, re.M)
    return dict(analysis='static-literal-scan-not-SwiftPM-evaluation', swiftToolsVersion=tool[1] if tool else None,
                dependencies=dependencies, targets=targets, products=products, restrictions=restrictions,
                limitations=sorted(set(limitations)), semanticClosureVerified=False)


def selected_local_targets(manifest, products):
    selected, pending = set(), []
    for product in products:
        roots = manifest['products'].get(product)
        if roots is None:
            return dict(status='unknown', reason='nonliteral or missing product target list: ' + product)
        pending.extend(roots)
    while pending:
        target = pending.pop()
        if target in selected:
            continue
        row = manifest['targets'].get(target)
        if row is None or row['localDependencies'] is None:
            return dict(status='unknown', reason='nonlocal/computed dependency for target: ' + target)
        selected.add(target); pending.extend(row['localDependencies'])
    return dict(status='literal-target-closure-only', targets=sorted(selected),
                externalProductDependenciesObserved=False, swiftPMResolutionMayStillReadAllPackageDependencies=True,
                note='Selected local products are not the whole Apelin worker/engine graph; no function was removed.')


def read_remote_manifest(pin, cache, fetch, timeout):
    """Only read pinned GitHub raw manifests, bounded to 1 MiB. Never fetch assets.

    Cache entries carry repository+revision+observed byte hash. They are evidence
    records, not authenticated source checkouts or SwiftPM artifact checksums.
    """
    host, path = repository(pin['location'])
    need(re.fullmatch(REVISION, pin['revision']) is not None, 'invalid manifest revision')
    if host != 'github.com' or len(path.strip('/').split('/')) != 2:
        return dict(status='unavailable', reason='only public GitHub raw manifest URLs are supported')
    url = 'https://raw.githubusercontent.com%s/%s/Package.swift' % (path, pin['revision'])
    key = sha(canonical([repository(pin['location']), pin['revision']]))
    dest = cache / (key + '.json') if cache else None
    evidence = None
    if dest and dest.is_file():
        record = json.loads(dest.read_text())
        need(record.get('url') == url and record.get('revision') == pin['revision'], 'manifest cache provenance mismatch')
        data = record['content'].encode('utf-8')
        need(len(data) <= MAX_MANIFEST and sha(data) == record.get('sha256'), 'manifest cache hash mismatch')
        evidence = record
    elif fetch:
        # urlopen may use configured proxies, but credentials are never emitted.
        try:
            request = urllib.request.Request(url, headers={'User-Agent': 'Minis-Pinned-Source-Catalog/1'})
            with urllib.request.urlopen(request, timeout=timeout) as response:
                need(response.url == url, 'unexpected pinned manifest redirect')
                data = response.read(MAX_MANIFEST + 1)
            need(len(data) <= MAX_MANIFEST, 'manifest exceeds 1 MiB limit')
            text = data.decode('utf-8')
            evidence = dict(url=url, revision=pin['revision'], sha256=sha(data), content=text,
                            provenance='HTTPS bytes read at locked commit; not checkout/tree/artifact verification')
            if dest:
                cache.mkdir(parents=True, exist_ok=True)
                dest.write_text(json.dumps(evidence, indent=2) + '\n')
        except (OSError, urllib.error.URLError, UnicodeError) as error:
            # Never serialize exception URLs/proxy credentials or environment.
            return dict(status='unavailable', url=url, attempted=True, reason='network read failed: ' + type(error).__name__)
    if evidence is None:
        return dict(status='unavailable', url=url, attempted=False, reason='no pinned manifest bytes cached; network disabled')
    return dict(status='observed', url=url, revision=pin['revision'], sha256=evidence['sha256'],
                checksumScope='manifest-bytes-only; NOT source-tree or binary-artifact checksum',
                analysis=scan_manifest(evidence['content'].encode('utf-8')))


def load_project(root):
    spec = importlib.util.spec_from_file_location('minis_catalog_pbx', root / 'tools/apelin-preflight.py')
    module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
    return module.Project(root / PROJECT)


def generate(root, lock=None, cache=None, fetch=False, timeout=10):
    root = root.resolve()
    project = load_project(root)
    targets = project.inventory('Minis', 'Release')
    need(not project.issues, 'unsupported PBX inventory: ' + '; '.join(project.issues))
    errors, blockers, warnings, inputs = [], [], [], []
    def input_file(path):
        inputs.append(dict(path=path.relative_to(root).as_posix(), sha256=sha(path.read_bytes())))
    input_file(root / PROJECT)
    input_file(root / 'tools/apelin-preflight.py')
    if (root / 'tools/minis-source-catalog.py').is_file():
        input_file(root / 'tools/minis-source-catalog.py')
    app_lock = (lock if lock is not None else root / APP_LOCK).resolve()
    need(app_lock.is_relative_to(root / 'src/ios') and app_lock.name == 'Package.resolved',
         '--lock must be a main-app Package.resolved under src/ios; embedded locks cannot substitute')
    lockfiles = []
    if not app_lock.is_file():
        lockfiles.append(dict(path=app_lock.relative_to(root).as_posix(), scope='main-app', status='missing', pins=[]))
        blockers.append('main-app Package.resolved missing; PBX ranges/exact versions are not full Git revision pins')
    for path, scope in [(app_lock, 'main-app')] + [(p, 'embedded-independent') for p in sorted((root / 'DevKit/Apelin').rglob('Package.resolved'))]:
        if not path.is_file():
            continue
        need(not path.is_symlink() and path.resolve().is_relative_to(root), 'unsafe lockfile path: ' + str(path))
        try:
            pins = read_lock(path)
            lockfiles.append(dict(path=path.relative_to(root).as_posix(), scope=scope, status='observed',
                                  sha256=sha(path.read_bytes()), pins=pins))
        except (CatalogError, ValueError, TypeError, KeyError) as error:
            errors.append(str(error))
            lockfiles.append(dict(path=path.relative_to(root).as_posix(), scope=scope, status='invalid', pins=[]))
        input_file(path)
    outer = {p['identity']: p for f in lockfiles if f['scope'] == 'main-app' for p in f['pins']}
    direct, by_ref = [], {}
    for target in targets:
        for package in target['packages']:
            refid = package['reference']
            if refid not in by_ref:
                ref = package['package']
                item = dict(reference=refid, referenceSha256=sha(canonical(ref)), products=[], targets=[])
                if ref.get('isa') == 'XCLocalSwiftPackageReference':
                    path = local_path(root, project.base, ref['relativePath'], root / 'DevKit/Apelin/Packages')
                    item.update(kind='local-source', identity=path.name.lower(), path=path.relative_to(root).as_posix(),
                                location=ref['relativePath'], pin=None,
                                pinPolicy='local bytes are bound by observed manifest hash, not a fabricated Git revision')
                elif ref.get('isa') == 'XCRemoteSwiftPackageReference':
                    url = ref['repositoryURL']; repository(url)
                    ident = identity(url); pin = outer.get(ident)
                    item.update(kind='external-source-package', identity=ident, location=url,
                                requirement=ref.get('requirement', {}), pin=pin)
                    if pin is None:
                        blockers.append('direct package lacks main-app lock pin: ' + ident)
                    else:
                        try:
                            need(repository(url) == repository(pin['location']), 'direct pin location mismatch: ' + ident)
                            need(pin_matches(pin, item['requirement']), 'direct pin violates PBX requirement: ' + ident)
                        except CatalogError as error:
                            errors.append(str(error))
                else:
                    raise CatalogError('unsupported package reference: ' + str(ref))
                by_ref[refid] = item; direct.append(item)
            by_ref[refid]['products'].append(package['product'])
            by_ref[refid]['targets'].append(target['name'])
    for item in direct:
        item['products'] = sorted(set(item['products'])); item['targets'] = sorted(set(item['targets']))
    # Two PBX URLs with the same identity are never silently collapsed.
    identities = {}
    for item in direct:
        signature = repository(item['location']) if item['kind'] != 'local-source' else item['path']
        if item['identity'] in identities and identities[item['identity']] != signature:
            errors.append('conflicting direct package identity/location: ' + item['identity'])
        identities[item['identity']] = signature
    collisions = conflicts(lockfiles)
    for collision in collisions:
        warnings.append('independent lock revisions conflict (not auto-merged): ' + collision['identity'])
        if any(p['scope'] == 'main-app' for p in collision['occurrences']):
            blockers.append('main/embedded identity revision conflict: ' + collision['identity'])
    local, seen, queue = [], set(), [(root / d['path'], d['products']) for d in direct if d['kind'] == 'local-source']
    remote_requests = dict(outer)
    while queue:
        path, products = queue.pop(0)
        if path in seen:
            continue
        seen.add(path)
        need(len(seen) <= 128, 'local manifest traversal limit exceeded')
        manifest_path = path / 'Package.swift'
        data = manifest_path.read_bytes(); input_file(manifest_path)
        analysis = scan_manifest(data)
        row = dict(identity=path.name.lower(), path=path.relative_to(root).as_posix(),
                   manifestSha256=sha(data), analysis=analysis)
        if products:
            row['selectedProducts'] = sorted(products)
            row['selectedTargetClosure'] = selected_local_targets(analysis, products)
        local.append(row)
        own_lock = path / 'Package.resolved'
        own_pins = {p['identity']: p for f in lockfiles if root / f['path'] == own_lock for p in f['pins']}
        for dep in analysis['dependencies']:
            if dep['kind'] == 'local':
                child = local_dependency_path(root, path, dep['path'])
                dep['resolvedLocalPath'] = child.relative_to(root).as_posix()
                if child.is_relative_to(root / 'deps/local-swift59'):
                    input_file(root / 'deps/local-swift59/SOURCE-LOCK.json')
                queue.append((child, []))
            else:
                repository(dep['location'])
                pin = outer.get(dep['identity']) or own_pins.get(dep['identity'])
                dep['pin'] = pin
                dep['pinScope'] = 'main-app' if dep['identity'] in outer else 'embedded-independent-only'
                dep['selectedMainProductDependency'] = 'not-proven; package-declaration is not product linkage'
                if pin is None:
                    blockers.append('local manifest dependency lacks a scope-matched lock pin: ' + dep['identity'])
                elif repository(pin['location']) != repository(dep['location']):
                    errors.append('local manifest pin location mismatch: ' + dep['identity'])
                else:
                    try:
                        need(manifest_pin_matches(pin, dep['requirement']), 'local manifest pin violates requirement: ' + dep['identity'])
                    except CatalogError as error:
                        errors.append(str(error))
                    if dep['identity'] in remote_requests and remote_requests[dep['identity']]['revision'] != pin['revision']:
                        blockers.append('local/main manifest request revision conflict: ' + dep['identity'])
                    else:
                        remote_requests[dep['identity']] = pin
        if analysis['limitations']:
            blockers.append('local manifest static-analysis limits: ' + row['path'])
    reads, packages, processed = [], [], set()
    # A lock pin is not itself evidence of dependency edges. Follow only literal
    # manifest declarations with already-known pins; never resolve a version.
    pending = sorted(remote_requests)
    while pending:
        ident = pending.pop(0)
        if ident in processed:
            continue
        processed.add(ident)
        need(len(processed) <= 256, 'remote manifest traversal limit exceeded')
        pin = remote_requests[ident]
        observed = read_remote_manifest(pin, cache, fetch, timeout)
        reads.append(dict(identity=ident, **observed))
        packages.append(dict(pin, sourceType='remote-source-package', mainAppLocked=ident in outer,
                             sourceCheckoutVerified=False, sourceTreeSha256=None,
                             manifestStatus=observed['status'],
                             restrictions=(observed.get('analysis', {}).get('restrictions')
                                           if observed['status'] == 'observed' else None),
                             restrictionsVerified=False))
        if observed['status'] != 'observed':
            blockers.append('pinned manifest unavailable; artifacts/macros/plugins unknown: ' + ident)
            continue
        analysis = observed['analysis']
        for dep in analysis['dependencies']:
            if dep['kind'] == 'local':
                blockers.append('remote sibling path needs verified checkout, not a raw manifest: ' + ident)
                continue
            dep_pin = outer.get(dep['identity'])
            dep['pin'] = dep_pin
            dep['edgeEvidence'] = 'literal-manifest-declaration; conditional/product reachability not evaluated'
            if dep_pin is None:
                blockers.append('observed transitive dependency lacks main-app lock pin: ' + dep['identity'])
            elif repository(dep_pin['location']) != repository(dep['location']):
                errors.append('transitive manifest pin location mismatch: ' + dep['identity'])
            else:
                try:
                    need(manifest_pin_matches(dep_pin, dep['requirement']), 'transitive pin violates manifest requirement: ' + dep['identity'])
                except CatalogError as error:
                    errors.append(str(error))
                if dep['identity'] not in processed:
                    remote_requests[dep['identity']] = dep_pin; pending.append(dep['identity'])
        if analysis['restrictions']:
            blockers.append('binary/macro/plugin requires reviewed device/host handling: ' + ident)
        if analysis['limitations']:
            blockers.append('remote manifest static-analysis limits: ' + ident)
    unknown = [d['identity'] for d in direct if d['kind'] == 'external-source-package' and not d['pin']]
    for ident in unknown:
        packages.append(dict(identity=ident, location=next(d['location'] for d in direct if d['identity'] == ident),
                             revision=None, version=None, branch=None, mainAppLocked=False,
                             sourceType='unlocked-external-package', sourceCheckoutVerified=False,
                             sourceTreeSha256=None, manifestStatus='blocked-no-pin', restrictions=None,
                             restrictionsVerified=False))
    required = sorted({p['product'] for t in targets for p in t['packages']})
    # A pin-only gate is useful independently of source acquisition. Inner lock
    # conflicts are reported but independent workspaces do not all link to Minis.
    lock_passed = bool(outer) and not unknown and not errors and not any(
        any(p['scope'] == 'main-app' for p in c['occurrences']) for c in collisions)
    return dict(schemaVersion=1, kind='minis-main-source-catalog', status='blocked' if errors or unknown or not outer else 'partial',
                sourceBuildReady=False, compilationSucceeded=False, completeBuildRecipe=False,
                sourceGraphComplete=False, lockValidationPassed=lock_passed,
                requiredProducts=required, targetClosure=[t['name'] for t in targets],
                directPackages=sorted(direct, key=lambda d: d['identity']), localPackages=sorted(local, key=lambda d: d['path']),
                packages=sorted(packages, key=lambda d: d['identity']), lockfiles=lockfiles,
                identityConflicts=collisions, manifestReads=reads, errors=sorted(set(errors)),
                blockers=sorted(set(blockers)), warnings=sorted(set(warnings)),
                provenance=dict(project=PROJECT, mainLock=app_lock.relative_to(root).as_posix(),
                                inputs=sorted(inputs, key=lambda x: x['path']),
                                policy='Only main-app Package.resolved authorizes main remote pins. Embedded locks remain independent evidence; no resolution, upgrade, fabricated hashes or manifest execution.'),
                limits=['Literal manifest declarations are not evaluated SwiftPM product/target resolution.',
                        'Package@swift-*.swift variants, computed manifests, platform/toolchain conditions, source trees and generated accessors require actual SwiftPM/toolchain review.',
                        'No source checkout, artifact, macro host, plugin, compiler, linker, iOS16 runtime, or resource build was validated.',
                        'This is NOT the devkit-cache-build.py --sources checkout catalog or minis-cache-build.py executable recipe.'])


def verify_catalog(catalog, actual):
    need(catalog.get('schemaVersion') == 1 and catalog.get('kind') == actual['kind'], 'catalog schema/kind mismatch')
    for key in ('requiredProducts', 'targetClosure', 'directPackages', 'localPackages', 'packages',
                'lockfiles', 'identityConflicts', 'provenance', 'lockValidationPassed', 'status',
                'errors', 'blockers', 'warnings', 'limits'):
        need(catalog.get(key) == actual[key], 'catalog stale/tampered or coverage incomplete: ' + key)
    need(all(catalog.get(key) is False for key in ('sourceBuildReady', 'sourceGraphComplete',
              'compilationSucceeded', 'completeBuildRecipe')),
         'catalog may not claim build/semantic closure success or omit its limitations')
    # Network attempts can differ when rechecking offline, but observed bytes,
    # analysis, missing identities and restriction visibility cannot be omitted.
    def evidence(rows):
        return [{k: v for k, v in row.items() if k not in ('attempted', 'reason')} for row in rows]
    need(evidence(catalog.get('manifestReads', [])) == evidence(actual['manifestReads']),
         'manifest evidence missing/changed or restrictions concealed')
    return True


def arguments(argv=None):
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--root', type=Path, default=ROOT)
    p.add_argument('--lock', type=Path, help='explicit main Package.resolved inside --root; never an embedded lock substitute')
    p.add_argument('--output', type=Path)
    p.add_argument('--manifest-cache', type=Path, help='reviewed raw manifest evidence JSON directory')
    p.add_argument('--fetch-manifests', action='store_true', help='read at most 1 MiB per pinned GitHub manifest; no assets')
    p.add_argument('--timeout', type=int, default=10)
    p.add_argument('--check-catalog', type=Path, help='fail on stale/tampered direct pins, local paths or evidence')
    p.add_argument('--validate-lock', action='store_true', help='exit zero only for complete compatible main direct pins')
    p.add_argument('--require-closure', action='store_true', help='fail unless semantic source closure is verified (not implemented by static scanner)')
    p.add_argument('--allow-partial', action='store_true', help='allow report generation exit zero despite blocked/partial catalog')
    return p.parse_args(argv)


def main(argv=None):
    args = arguments(argv)
    try:
        need(1 <= args.timeout <= 60, '--timeout must be 1..60 seconds')
        need(not (args.allow_partial and (args.validate_lock or args.require_closure)), '--allow-partial cannot weaken a validation gate')
        root = args.root.resolve()
        lock = args.lock if args.lock is None or args.lock.is_absolute() else root / args.lock
        report = generate(root, lock, args.manifest_cache, args.fetch_manifests, args.timeout)
        if args.check_catalog:
            verify_catalog(json.loads(args.check_catalog.read_text()), report)
        text = json.dumps(report, ensure_ascii=False, indent=2) + '\n'
        if args.output:
            need(args.output.resolve() not in {root / p['path'] for p in report['provenance']['inputs']}, 'output would overwrite catalog input')
            args.output.parent.mkdir(parents=True, exist_ok=True); args.output.write_text(text)
        else:
            print(text, end='')
        if args.require_closure:
            return 0 if report['sourceGraphComplete'] else 2
        if args.validate_lock:
            return 0 if report['lockValidationPassed'] else 2
        return 0 if args.allow_partial or (report['lockValidationPassed'] and not report['blockers']) else 2
    except (CatalogError, OSError, ValueError, TypeError, KeyError, AttributeError) as error:
        print(json.dumps(dict(status='blocked', sourceBuildReady=False, compilationSucceeded=False,
                              error=str(error)), ensure_ascii=False), file=sys.stderr)
        return 2


if __name__ == '__main__':
    raise SystemExit(main())
