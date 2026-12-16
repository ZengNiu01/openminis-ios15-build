#!/usr/bin/env python3
"""Read-only, target-scoped SwiftPM requirements inventory; never executes Swift.

Only literal product/target/dependency arrays are supported. Unknown graph syntax
fails closed. Package tools metadata, language modes and semantic compilation are
separate facts. See docs/SOURCE-REQUIREMENTS.md for the declaration envelope.
"""
import argparse
import importlib.util
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
DEVKIT_TARGETS = ('Apelind', 'WorkerEnvironment', 'WorkerBuild', 'WorkerAgent',
                  'WorkerDiagnostics', 'WorkerLogReader')
BUILD_TARGETS = ('mainapp',) + DEVKIT_TARGETS


class RequirementsError(ValueError):
    pass


def version(value):
    return tuple(int(x) for x in value.split('.'))


def tokens(text):
    """Comments are not edges. Strings stay atomic, including URL punctuation."""
    result, i = [], 0
    while i < len(text):
        if text[i].isspace():
            i += 1
        elif text.startswith('//', i):
            end = text.find('\n', i)
            i = len(text) if end < 0 else end + 1
        elif text.startswith('/*', i):
            depth, i = 1, i + 2
            while depth and i < len(text):
                if text.startswith('/*', i):
                    depth, i = depth + 1, i + 2
                elif text.startswith('*/', i):
                    depth, i = depth - 1, i + 2
                else:
                    i += 1
            if depth:
                raise RequirementsError('unterminated Swift comment')
        elif text[i] == '"':
            match = re.match(r'"(?:\\.|[^"\\])*"', text[i:], re.S)
            if not match or text.startswith('"""', i):
                raise RequirementsError('unsupported/multiline Swift string')
            result.append(match[0])
            i += len(match[0])
        else:
            match = re.match(r'[A-Za-z_][A-Za-z_0-9]*|[0-9]+|.', text[i:], re.S)
            result.append(match[0])
            i += len(match[0])
    return result


def split(parts, separator=','):
    groups, current, stack = [], [], []
    pairs = {')': '(', ']': '[', '}': '{'}
    for token in parts:
        if token in ('(', '[', '{'):
            stack.append(token)
        elif token in pairs:
            if not stack or stack.pop() != pairs[token]:
                raise RequirementsError('unbalanced Swift expression')
        if token == separator and not stack:
            groups.append(current)
            current = []
        else:
            current.append(token)
    if stack:
        raise RequirementsError('unbalanced Swift expression')
    if current:
        groups.append(current)
    return groups


def literal(expr):
    if len(expr) != 1 or not expr[0].startswith('"') or '\\(' in expr[0]:
        raise RequirementsError('expected non-interpolated string literal: ' + ''.join(expr))
    try:
        return json.loads(expr[0])
    except ValueError as exc:
        raise RequirementsError('unsupported Swift string escape') from exc


def array(expr):
    if not expr or expr[0] != '[' or expr[-1] != ']':
        raise RequirementsError('computed/nonliteral array: ' + ''.join(expr)[:160])
    return split(expr[1:-1])  # also rejects array concatenation/map via balancing


def call(expr):
    try:
        start = expr.index('(')
    except ValueError as exc:
        raise RequirementsError('expected literal call: ' + ''.join(expr)[:160]) from exc
    if expr[-1] != ')':
        raise RequirementsError('computed call expression')
    name, arguments = ''.join(expr[:start]), {}
    for value in split(expr[start + 1:-1]):
        pieces = split(value, ':')
        if len(pieces) == 2 and len(pieces[0]) == 1:
            key = pieces[0][0]
            if key in arguments:
                raise RequirementsError('duplicate call argument: ' + key)
            arguments[key] = pieces[1]
        elif len(pieces) == 1:
            arguments.setdefault('_', []).append(value)
        else:
            raise RequirementsError('unsupported call argument')
    return name, arguments


def identity(value):
    return value.rstrip('/').rsplit('/', 1)[-1].removesuffix('.git').lower()


def binding_array(expr, ts):
    """Expand an immutable literal SwiftSetting array, not arbitrary Swift code."""
    if len(expr) != 1 or not re.fullmatch('[A-Za-z_][A-Za-z_0-9]*', expr[0]):
        return expr
    symbol = expr[0]
    starts = [i for i in range(len(ts) - 1) if ts[i:i + 2] == ['let', symbol]]
    if len(starts) != 1:
        return expr
    i = starts[0] + 2
    while i < len(ts) and ts[i] != '=':
        if ts[i] in ('let', 'var', '{', '}'):
            return expr
        i += 1
    if i + 1 >= len(ts) or ts[i + 1] != '[':
        return expr
    start, depth = i + 1, 0
    for end in range(start, len(ts)):
        if ts[end] == '[':
            depth += 1
        elif ts[end] == ']':
            depth -= 1
            if not depth:
                if end + 1 < len(ts) and ts[end + 1] in ('+', '.', '?'):
                    return expr
                return ts[start:end + 1]
    return expr


def manifest(path):
    text = path.read_text()
    header = re.match(r'\s*//\s*swift-tools-version\s*:\s*([0-9]+\.[0-9]+(?:\.[0-9]+)?)', text)
    if not header:
        raise RequirementsError('missing swift-tools-version: ' + str(path))
    ts = tokens(text)
    # Conditional manifest code can alter the graph and is not evaluated here.
    if any(ts[i:i + 2] in (['#', 'if'], ['#', 'elseif']) for i in range(len(ts) - 1)):
        raise RequirementsError('conditional manifest needs SwiftPM evaluation: ' + str(path))
    starts = [i for i in range(len(ts) - 4) if ts[i:i + 5] == ['let', 'package', '=', 'Package', '(']]
    if len(starts) != 1:
        raise RequirementsError('expected one literal let package = Package(...)')
    start, depth, end = starts[0] + 3, 0, None
    for i in range(start + 1, len(ts)):
        if ts[i] == '(':
            depth += 1
        elif ts[i] == ')':
            depth -= 1
            if not depth:
                end = i + 1
                break
    if end is None or any(t == 'package' for t in ts[end:]):
        raise RequirementsError('unterminated or subsequently mutated package')
    _, args = call(ts[start:end])
    result = {'path': str(path.resolve()), 'name': literal(args['name']),
              'toolsVersion': header[1], 'products': {}, 'targets': {}, 'dependencies': [],
              'languageModes': [], 'languageModeOrigin': 'SwiftPM default'}
    for field in ('swiftLanguageVersions', 'swiftLanguageModes'):
        if field in args:
            result['languageModes'] = [mode(x) for x in array(args[field])]
            result['languageModeOrigin'] = field
    if not result['languageModes']:
        result['languageModes'] = ['6' if version(header[1]) >= (6, 0) else '5']
    for expr in array(args.get('products', ['[', ']'])):
        kind, value = call(expr)
        if kind not in ('.library', '.executable', '.plugin'):
            raise RequirementsError('unsupported product: ' + kind)
        name = literal(value['name'])
        if name in result['products']:
            raise RequirementsError('duplicate product: ' + name)
        result['products'][name] = [literal(x) for x in array(value['targets'])]
    for expr in array(args.get('dependencies', ['[', ']'])):
        kind, value = call(expr)
        if kind != '.package':
            raise RequirementsError('unsupported package declaration: ' + kind)
        if ('path' in value) == ('url' in value):
            raise RequirementsError('dependency must have exactly one literal path/url')
        field = 'path' if 'path' in value else 'url'
        location = literal(value[field])
        result['dependencies'].append({'kind': field, 'location': location,
            'identity': identity(location),
            'alias': literal(value['name']).lower() if 'name' in value else identity(location),
            'requirementExpression': {k: ''.join(v) if k != '_' else [''.join(x) for x in v]
                                      for k, v in value.items() if k not in ('name', 'path', 'url')}})
    for expr in array(args.get('targets', ['[', ']'])):
        kind, value = call(expr)
        if kind not in ('.target', '.executableTarget', '.testTarget', '.systemLibrary', '.binaryTarget', '.macro', '.plugin'):
            raise RequirementsError('unsupported target declaration: ' + kind)
        name = literal(value['name'])
        if name in result['targets']:
            raise RequirementsError('duplicate target: ' + name)
        result['targets'][name] = {'name': name, 'kind': kind,
            'dependencies': array(value.get('dependencies', ['[', ']'])),
            'settings': binding_array(value.get('swiftSettings', []), ts),
            'settingsExpression': ''.join(value.get('swiftSettings', [])),
            'pluginsExpression': ''.join(value.get('plugins', [])),
            'languageModes': result['languageModes'],
            'path': literal(value['path']) if 'path' in value else None}
    return result


def mode(expr):
    value = ''.join(expr)
    if re.fullmatch(r'\.v[456](?:_[0-9]+)?', value):
        return value[2:].replace('_', '.')
    raise RequirementsError('unrecognized Swift language mode: ' + value)


def module_at(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class Inventory:
    def __init__(self, sources=None, platform='iOS'):
        self.sources = sources or {}
        self.platform = platform
        self.packages, self.selected, self.edges = {}, {}, []
        self.blockers, self.unresolved, self.declarations = [], [], []
        self.failed, self.envelope, self.visiting = set(), set(), set()

    def block(self, code, detail, **fields):
        record = dict(code=code, detail=detail, **fields)
        if record not in self.blockers:
            self.blockers.append(record)

    def load(self, directory):
        directory = str(Path(directory).resolve())
        if directory in self.failed:
            return None
        if directory not in self.packages:
            try:
                self.packages[directory] = manifest(Path(directory) / 'Package.swift')
                variants = sorted(str(p) for p in Path(directory).glob('Package@swift-*.swift'))
                if variants:
                    self.block('manifest-variant-unselected', 'Compiler-dependent manifests require an explicit SwiftPM selection',
                               packagePath=directory, manifests=variants)
            except (OSError, RequirementsError, KeyError, IndexError) as exc:
                self.failed.add(directory)
                self.block('manifest-unavailable-or-unsupported', str(exc), packagePath=directory)
                return None
        return self.packages[directory]

    def dependency_path(self, parent, dep):
        if dep['kind'] == 'path':
            return (Path(parent) / dep['location']).resolve()
        value = self.sources.get(dep['location'])
        return Path(value).resolve() if value else None

    def missing(self, parent, dep, reason, role, product=None):
        record = dict(packagePath=parent, dependency=dep, reason=reason,
                      role=role, product=product)
        if record not in self.unresolved:
            self.unresolved.append(record)
        self.block('unresolved-dependency', reason, **record)

    def declarations_from(self, directory):
        """Conservative resolution envelope, NOT the target compilation closure."""
        directory = str(Path(directory).resolve())
        if directory in self.envelope:
            return
        self.envelope.add(directory)
        package = self.load(directory)
        if not package:
            return
        for dep in package['dependencies']:
            path = self.dependency_path(directory, dep)
            self.declarations.append(dict(packagePath=directory, **dep,
                                          resolvedPath=str(path) if path else None))
            if path:
                self.declarations_from(path)
            else:
                self.missing(directory, dep, 'No local source checkout for declared dependency',
                             'manifest-declaration-envelope')

    def product(self, directory, product, chain):
        directory = str(Path(directory).resolve())
        package = self.load(directory)
        if not package:
            return
        if product not in package['products']:
            self.block('missing-product', 'Selected product is absent from manifest',
                       packagePath=directory, product=product, chain=chain)
            return
        for target in package['products'][product]:
            self.target(directory, target, chain + [package['name'] + ':' + product])

    def enabled(self, expr):
        if not expr:
            return True
        kind, value = call(expr)
        if kind != '.when' or set(value) != {'platforms'}:
            raise RequirementsError('unsupported dependency condition: ' + ''.join(expr))
        platforms = [''.join(x).removeprefix('.') for x in array(value['platforms'])]
        if not platforms or any(not re.fullmatch('[A-Za-z0-9]+', x) for x in platforms):
            raise RequirementsError('nonliteral platform condition')
        return self.platform in platforms

    def target(self, directory, target, chain):
        key = directory + ':' + target
        if key in self.visiting:
            self.block('target-dependency-cycle', 'Cyclic target dependency', target=key, chain=chain)
            return
        if key in self.selected:
            return
        package = self.load(directory)
        if not package:
            return
        value = package['targets'].get(target)
        if not value:
            self.block('missing-target', 'Selected target is absent from manifest',
                       packagePath=directory, target=target, chain=chain)
            return
        row = dict(packagePath=directory, package=package['name'], target=target,
                   kind=value['kind'], reachedBy=chain, languageModes=value['languageModes'],
                   languageModeOrigin=package['languageModeOrigin'],
                   compilerSettingsParsed=True, compilerSettingsVerified=False,
                   swiftSettingsExpression=value['settingsExpression'])
        self.selected[key] = row
        self.visiting.add(key)
        if value['pluginsExpression'] not in ('', '[]'):
            self.block('selected-build-plugin', 'Selected target has a build plugin requiring reviewed host support',
                       source=key, expression=value['pluginsExpression'])
        if value['kind'] in ('.binaryTarget', '.macro', '.plugin', '.testTarget'):
            self.block('unsupported-selected-target', 'Selected binary/macro/plugin/test requires explicit review', **row)
        if value['settings']:
            try:
                settings = array(value['settings'])
                for setting in settings:
                    kind, args = call(setting)
                    if kind == '.swiftLanguageMode':
                        if set(args) != {'_'} or len(args['_']) != 1:
                            raise RequirementsError('conditional Swift language override')
                        row['languageModes'] = [mode(args['_'][0])]
                        row['languageModeOrigin'] = 'target swiftLanguageMode'
                    elif kind in ('.enableUpcomingFeature', '.enableExperimentalFeature'):
                        row.setdefault('featureExpressions', []).append(''.join(setting))
                    else:
                        raise RequirementsError('unreviewed compiler option: ' + ''.join(setting))
            except RequirementsError as exc:
                row['compilerSettingsParsed'] = False
                row['opaqueCompilerSettings'] = True
                self.block('opaque-compiler-settings', str(exc), source=key,
                           expression=value['settingsExpression'])
        for expr in value['dependencies']:
            try:
                if len(expr) == 1 and expr[0].startswith('"'):
                    name = literal(expr)
                    if name in package['targets']:
                        self.edges.append(dict(source=key, target=directory + ':' + name, kind='target'))
                        self.target(directory, name, chain + [key])
                        continue
                    raise RequirementsError('ambiguous by-name dependency: ' + name)
                kind, args = call(expr)
                if not self.enabled(args.get('condition', [])):
                    continue
                if kind == '.target':
                    name = literal(args['name'])
                    self.edges.append(dict(source=key, target=directory + ':' + name, kind='target'))
                    self.target(directory, name, chain + [key])
                    continue
                if kind != '.product' or 'package' not in args:
                    raise RequirementsError('product dependency must name its package')
                name, alias = literal(args['name']), literal(args['package']).lower()
                candidates = [x for x in package['dependencies'] if alias in (x['identity'], x['alias'])]
                if len(candidates) != 1:
                    raise RequirementsError('missing/ambiguous package declaration: ' + alias)
                dep = candidates[0]
                path = self.dependency_path(directory, dep)
                self.edges.append(dict(source=key, product=name, dependency=dep,
                                       packagePath=str(path) if path else None, kind='product'))
                if path:
                    self.product(path, name, chain + [key])
                else:
                    self.missing(directory, dep, 'Selected product has no local source checkout',
                                 'compile-required', name)
            except (RequirementsError, KeyError) as exc:
                self.block('unsupported-target-dependency', str(exc), source=key,
                           expression=''.join(expr))
        self.visiting.remove(key)


def roots_for(root, requested, configuration, sources):
    """Reuse only the small, guarded PBX parser; no compiler/recipe modules."""
    project_api = module_at(root / 'tools/apelin-preflight.py', 'source_requirements_pbx')
    projects, rows = {}, []
    for scope in requested:
        project_path = (root / 'src/ios/Minis.xcodeproj/project.pbxproj' if scope == 'mainapp'
                        else root / 'DevKit/Apelin/Apelin.xcodeproj/project.pbxproj')
        if project_path not in projects:
            projects[project_path] = project_api.Project(project_path)
        project = projects[project_path]
        native = project.inventory('Minis' if scope == 'mainapp' else scope, configuration)
        if scope != 'mainapp' and (len(native) != 1 or native[0]['name'] != scope):
            raise RequirementsError('DevKit native closure changed; explicit port required: ' + scope)
        for record in native:
            row = dict(buildTarget=scope, nativeTarget=record['name'],
                       project=str(project_path), languageMode=record['settings'].get('SWIFT_VERSION'),
                       sourceCount=sum(len(x['paths']) for x in record['sources']), products=[])
            memberships = list(record['packages'])
            # minis-compile also consumes framework-phase productRef entries.
            seen = {item['product'] for item in memberships}
            for entry in record['frameworks']:
                if entry.get('productRef'):
                    obj = project.objects[entry['productRef']]
                    if obj.get('isa') != 'XCSwiftPackageProductDependency':
                        raise RequirementsError('unrecognized framework productRef')
                    if obj['productName'] not in seen:
                        memberships.append(dict(product=obj['productName'],
                            package=project.objects.get(obj.get('package'), {})))
                        seen.add(obj['productName'])
            for item in memberships:
                ref = item['package']
                if ref.get('isa') == 'XCLocalSwiftPackageReference':
                    path = (project.base / ref['relativePath']).resolve()
                    dep = dict(kind='path', location=ref['relativePath'])
                elif ref.get('isa') == 'XCRemoteSwiftPackageReference':
                    url = ref['repositoryURL']
                    path = Path(sources[url]).resolve() if url in sources else None
                    dep = dict(kind='url', location=url, requirement=ref.get('requirement'))
                else:
                    raise RequirementsError('unknown Xcode package reference: ' + repr(ref))
                row['products'].append(dict(product=item['product'], packagePath=str(path) if path else None,
                                            dependency=dep))
            rows.append(row)
        if project.issues:
            raise RequirementsError('Xcode inventory incomplete: ' + '; '.join(project.issues))
    return rows


def analyze(root=ROOT, build_targets=None, sources=None, configuration='Release'):
    """Reusable API. sources is {exact_repository_url: local_checkout_path}."""
    root, requested = Path(root).resolve(), list(build_targets or BUILD_TARGETS)
    unknown = set(requested) - set(BUILD_TARGETS)
    if unknown:
        raise RequirementsError('unknown build targets: ' + ', '.join(sorted(unknown)))
    requested = list(dict.fromkeys(requested))
    inv = Inventory(sources)
    report = dict(schemaVersion=1, mode='read-only-static-target-scope', buildTargets=requested,
                  configuration=configuration, platform='iOS', compilerExecuted=False,
                  semanticCompilationVerified=False, swiftPMResolutionVerified=False,
                  buildReady=False, sourceCatalogProvenanceVerified=False)
    try:
        roots = roots_for(root, requested, configuration, inv.sources)
    except (OSError, ValueError, KeyError, IndexError) as exc:
        inv.block('native-graph-unavailable', str(exc))
        roots = []
    for row in roots:
        for item in row['products']:
            path = item['packagePath']
            chain = [row['buildTarget'] + '/' + row['nativeTarget']]
            if path:
                inv.product(path, item['product'], chain)
                inv.declarations_from(path)
            else:
                inv.missing(row['project'], item['dependency'],
                            'Direct Xcode product has no local source checkout',
                            'compile-required', item['product'])
    compile_paths = {x['packagePath'] for x in inv.selected.values()}
    packages = []
    for path, package in sorted(inv.packages.items()):
        selected = sorted(x['target'] for x in inv.selected.values() if x['packagePath'] == path)
        packages.append(dict(package=package['name'], packagePath=path, manifest=package['path'],
                             toolsVersion=package['toolsVersion'],
                             role='compile-required' if selected else 'manifest-declaration-envelope-only',
                             selectedTargets=selected, declaredLanguageModes=package['languageModes'],
                             languageModeOrigin=package['languageModeOrigin']))
    compile_tools = [p['toolsVersion'] for p in packages if p['packagePath'] in compile_paths]
    envelope_tools = [p['toolsVersion'] for p in packages]
    modes = sorted({m for x in inv.selected.values() for m in x['languageModes']} |
                   {r['languageMode'] for r in roots if r['languageMode']}, key=version)
    mode_lower_bounds = [min(x['languageModes'], key=version) for x in inv.selected.values()]
    mode_lower_bounds += [r['languageMode'] for r in roots if r['languageMode']]
    excluded = []
    for path in sorted((root / 'DevKit/Apelin/Packages').glob('*/Package.swift')):
        directory = str(path.parent.resolve())
        if directory not in inv.envelope and directory not in compile_paths:
            excluded.append(dict(package=path.parent.name, packagePath=directory,
                                 reason='No selected native product, reachable target, or declared package edge'))
    report.update(nativeTargets=roots, packages=packages,
        selectedTargets=sorted(inv.selected.values(), key=lambda x: (x['package'], x['target'])),
        targetEdges=inv.edges, manifestDependencyDeclarations=inv.declarations,
        unresolvedDependencies=inv.unresolved, blockers=inv.blockers, excludedLocalPackages=excluded,
        requirements=dict(
            selectedManifestToolsVersionLowerBound=max(compile_tools, key=version) if compile_tools else None,
            declarationEnvelopeToolsVersionLowerBound=max(envelope_tools, key=version) if envelope_tools else None,
            declaredOrDefaultLanguageModes=modes,
            languageModeCompilerLowerBound=max(mode_lower_bounds, key=version) if mode_lower_bounds else None,
            languageModeSelectionVerified=False,
            languageModePolicy='minimum allowed mode per target, then maximum of target lower bounds; '
                'supported-mode lists are alternatives, not a requirement to use their highest mode',
            sourceSyntaxMinimumCompilerVersion=None,
            sourceSyntaxStatus='not inferred from tools-version or language mode; requires real compiler/typecheck',
            completeness='incomplete' if inv.blockers else 'literal local graph inventoried; not SwiftPM resolution',
            declarationEnvelopePolicy='all .package declarations of reachable packages, conservatively expanded; '
                'manifest-only packages are not asserted to be compiled or necessarily evaluated by a resolver'),
        limitations=[
            'Package.swift is executable Swift. This parser accepts literal graph fields only; no manifest execution.',
            'No source download, pin solving, revision/hash authentication, SDK check, plugin execution or compilation.',
            'Missing external packages may raise all reported lower bounds. No finite complete maximum is claimed.',
            'Language modes are not source syntax/SDK/ABI availability proofs. Opaque settings are exposed.',
            'A declared-but-unused dependency is in the separate resolution envelope, not the compile target closure.',
            'Excluding a package in this report does not remove files or disable any production feature.'])
    report['requiredPackages'] = [dict(name=p['package'], path=p['packagePath'],
        manifest=p['manifest'], minimumToolsVersion=p['toolsVersion'],
        selectedTargets=p['selectedTargets'], declaredLanguageModes=p['declaredLanguageModes'])
        for p in packages if p['role'] == 'compile-required']
    report['unusedPackages'] = [dict(name=p['package'], path=p['packagePath'], reason=p['reason'])
                                for p in excluded]
    report['unresolvedExternalDependencies'] = [dict(url=p['dependency']['location'],
        requiredBy=p['packagePath'], product=p['product'], role=p['role'], reason=p['reason'])
        for p in inv.unresolved if p['dependency'].get('kind') == 'url']
    report['minimumToolsVersion'] = report['requirements']['selectedManifestToolsVersionLowerBound']
    report['minimumToolsVersionComplete'] = not inv.blockers
    return report


def report(root=ROOT, build_targets=None, sources=None, configuration='Release'):
    """Stable consumer API; default is mainapp plus ALL six daemon/workers.

    requiredPackages has name/path/minimumToolsVersion/selectedTargets. Never
    discard blockers or unresolvedExternalDependencies when interpreting floors.
    """
    return analyze(root, build_targets, sources, configuration)


describe = report


def source_catalog(path):
    if path is None:
        return {}
    data = json.loads(path.read_text())
    if data.get('schemaVersion') != 1 or not isinstance(data.get('packages'), list):
        raise RequirementsError('sources catalog needs schemaVersion:1 and packages array')
    result = {}
    for row in data['packages']:
        url, directory = row['url'], Path(row['path'])
        if not isinstance(url, str) or url in result:
            raise RequirementsError('invalid/duplicate source catalog URL')
        result[url] = str((directory if directory.is_absolute() else path.parent / directory).resolve())
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=ROOT)
    parser.add_argument('--scope', choices=('mainapp', 'devkit', 'all'), default='all')
    parser.add_argument('--build-target', action='append', choices=BUILD_TARGETS,
                        help='repeat for an exact subset; overrides --scope')
    parser.add_argument('--configuration', choices=('Debug', 'Release'), default='Release')
    parser.add_argument('--sources', type=Path, help='optional local source catalog; no execution/fetch/trust verification')
    parser.add_argument('--output', type=Path, help='optional JSON report, also printed to stdout')
    args = parser.parse_args(argv)
    try:
        scopes = {'mainapp': ['mainapp'], 'devkit': list(DEVKIT_TARGETS), 'all': list(BUILD_TARGETS)}
        report = analyze(args.root, args.build_target or scopes[args.scope],
                         source_catalog(args.sources), args.configuration)
        text = json.dumps(report, indent=2, ensure_ascii=False) + '\n'
        if args.output:
            args.output.write_text(text)
        print(text, end='')
        return 2 if report['blockers'] else 0
    except (OSError, ValueError, KeyError, TypeError) as exc:
        print(json.dumps(dict(error=str(exc), compilerExecuted=False, buildReady=False)), file=sys.stderr)
        return 2


if __name__ == '__main__':
    raise SystemExit(main())
