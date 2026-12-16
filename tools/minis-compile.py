#!/usr/bin/env python3
"""Direct, unsigned iOS source build. See docs/DEVICE-DRIVER.md for cache v1.

No Xcode subprocesses, package resolution, signing, installation, or .deb output.
A plan is argv data, never evidence that a compiler or linker succeeded.
"""
import argparse
import fnmatch
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import shutil
import struct
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True


class BuildError(ValueError):
    pass


def need(test, message):
    if not test:
        raise BuildError(message)


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':'), ensure_ascii=False).encode()


def digest(value):
    return hashlib.sha256(value).hexdigest()


def tree_hash(path):
    """Files: SHA256(bytes). Trees: SHA256(canonical sorted [relative, filehash])."""
    path = Path(path)
    need(path.exists(), 'missing input: ' + str(path))
    need(not path.is_symlink(), 'symlink input is unsupported: ' + str(path))
    if path.is_file():
        h = hashlib.sha256()
        with path.open('rb') as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b''):
                h.update(block)
        return h.hexdigest()
    need(path.is_dir(), 'not a regular file/directory: ' + str(path))
    rows = []
    for directory, dirs, files in os.walk(path, followlinks=False):
        dirs[:] = sorted(x for x in dirs if x != '.git')
        base = Path(directory)
        for name in dirs + sorted(files):
            need(not (base / name).is_symlink(), 'symlink in input tree: ' + str(base / name))
        for name in sorted(files):
            p = base / name
            rows.append([p.relative_to(path).as_posix(), tree_hash(p)])
    return digest(canonical(sorted(rows)))


def inside(path, root):
    return path == root or root in path.parents


def relative_path(text):
    p = Path(text)
    need(text and not p.is_absolute() and '..' not in p.parts and '$' not in text,
         'expected a safe relative path, got ' + repr(text))
    return p


def checked_path(root, text):
    p = root / relative_path(text)
    need(inside(p.resolve(), root.resolve()), 'path escapes root: ' + str(p))
    return p


def verify_hash(path, expected):
    need(isinstance(expected, str) and re.fullmatch('[0-9a-f]{64}', expected),
         'missing/invalid sha256 for ' + str(path))
    actual = tree_hash(path)
    need(actual == expected, 'sha256 mismatch: %s (expected %s, got %s)' % (path, expected, actual))
    return path


def load_project(root):
    spec = importlib.util.spec_from_file_location('minis_pbx', root / 'tools/apelin-preflight.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.Project(root / 'src/ios/Minis.xcodeproj/project.pbxproj')


SCRIPT_HASHES = {
    'Generate Provider Customization': 'dfe99650edab2ae4454fb5f6016a21f994341de64d75836ea975fb6f9ab17b89',
    'Generate Debug Skill': '376700f363d6617cd721f6dc918554d5c19eae8644d63747f698ecfc4c3be0b6',
    'Strip Third-Party VAD Framework Symbols': 'c15f9c38f637277e00037e1963d5c0a1add6beba216165cb16622b7c2daf7592',
}
COMPILED = {'.xcassets', '.storyboard', '.xib', '.xcstrings', '.strings', '.stringsdict'}
# These affect Xcode diagnostics, IDE operations, signing, or post-build work.
# Code-generation/link/resource settings are handled explicitly below.
IGNORED_SETTINGS = set('''ALWAYS_SEARCH_USER_PATHS ASSETCATALOG_COMPILER_GENERATE_SWIFT_ASSET_SYMBOL_EXTENSIONS
CLANG_ANALYZER_NONNULL CLANG_ANALYZER_NUMBER_OBJECT_CONVERSION COPY_PHASE_STRIP
DEBUG_INFORMATION_FORMAT ENABLE_USER_SCRIPT_SANDBOXING LOCALIZATION_PREFERS_STRING_CATALOGS
MTL_ENABLE_DEBUG_INFO MTL_FAST_MATH VALIDATE_PRODUCT CODE_SIGN_ENTITLEMENTS CODE_SIGN_STYLE
DEVELOPMENT_TEAM SKIP_INSTALL SWIFT_EMIT_LOC_STRINGS ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES
ENABLE_PREVIEWS DEVELOPMENT_ASSET_PATHS GCC_DYNAMIC_NO_PIC ENABLE_TESTABILITY ONLY_ACTIVE_ARCH
ENABLE_DEBUG_DYLIB'''.split())
HANDLED_SETTINGS = set('''CLANG_CXX_LANGUAGE_STANDARD CLANG_ENABLE_MODULES CLANG_ENABLE_OBJC_ARC
CLANG_ENABLE_OBJC_WEAK ENABLE_NS_ASSERTIONS ENABLE_STRICT_OBJC_MSGSEND GCC_C_LANGUAGE_STANDARD
GCC_NO_COMMON_BLOCKS GCC_PREPROCESSOR_DEFINITIONS IPHONEOS_DEPLOYMENT_TARGET SDKROOT
SWIFT_COMPILATION_MODE CURRENT_PROJECT_VERSION GENERATE_INFOPLIST_FILE INFOPLIST_FILE
LD_RUNPATH_SEARCH_PATHS MARKETING_VERSION PRODUCT_BUNDLE_IDENTIFIER PRODUCT_NAME
PRODUCT_MODULE_NAME SWIFT_ACTIVE_COMPILATION_CONDITIONS SWIFT_VERSION TARGETED_DEVICE_FAMILY
FRAMEWORK_SEARCH_PATHS HEADER_SEARCH_PATHS LIBRARY_SEARCH_PATHS SWIFT_INCLUDE_PATHS
ISH_LIBS_DIR OTHER_LDFLAGS OTHER_SWIFT_FLAGS OTHER_CFLAGS OTHER_CPLUSPLUSFLAGS
SWIFT_OBJC_BRIDGING_HEADER SWIFT_OPTIMIZATION_LEVEL GCC_OPTIMIZATION_LEVEL
EXCLUDED_ARCHS VALID_ARCHS ARCHS ANTHROPIC_OAUTH_IDENTIFIER_PROMPT
ASSETCATALOG_COMPILER_APPICON_NAME ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME
ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS'''.split())


def xcconfig(path, seen=None):
    """Deliberately small xcconfig grammar: fail on unimplemented expressions."""
    seen = set() if seen is None else seen
    need(path not in seen, 'xcconfig include cycle: ' + str(path))
    need(path.is_file(), 'missing xcconfig: %s; copy the .example even for an empty customization' % path)
    result = {}
    for number, line in enumerate(path.read_text().splitlines(), 1):
        line = line.strip()
        if not line or line.startswith('//'):
            continue
        include = re.fullmatch(r'#include(\?)?\s+"([^"]+)"', line)
        if include:
            child = path.parent / include[2]
            if not include[1] or child.exists():
                result.update(xcconfig(child.resolve(), seen | {path}))
            continue
        match = re.fullmatch(r'([A-Za-z_][A-Za-z_0-9]*(?:\[[^\]]+\])*)\s*=\s*(.*?);?', line)
        need(match is not None and not line.endswith('\\') and '/*' not in line,
             'unsupported xcconfig syntax: %s:%d' % (path, number))
        value = match[2]
        need('//' not in value, 'inline // in xcconfig unsupported (use an environment override): %s:%d' % (path, number))
        if value.startswith('"') and value.endswith('"'):
            value = value[1:-1]
        result[match[1]] = value
    return result


def evaluated_settings(project, target, configuration, sdk):
    values = {}
    for owner in (project.project, project.objects[target['id']]):
        conf = project.config(owner, configuration)
        if conf.get('baseConfigurationReference'):
            paths = project.file(conf['baseConfigurationReference'])
            need(len(paths) == 1, 'ambiguous base configuration')
            layers = [xcconfig(Path(paths[0])), conf.get('buildSettings', {})]
        else:
            layers = [conf.get('buildSettings', {})]
        for layer in layers:
            for key, value in layer.items():
                match = re.fullmatch(r'([^\[]+)((?:\[[^\]]+\])*)', key)
                need(match is not None, 'unsupported setting name: ' + key)
                applies = True
                for selector in re.findall(r'\[([^\]]+)\]', match[2]):
                    field, sep, pattern = selector.partition('=')
                    env = {'sdk': 'iphoneos', 'arch': 'arm64', 'config': configuration}
                    need(sep and field in env, 'unsupported setting condition: ' + key)
                    applies = applies and fnmatch.fnmatchcase(env[field], pattern)
                if not applies:
                    continue
                name = match[1]
                inherited = values.get(name, '')
                inherited = ' '.join(inherited) if isinstance(inherited, list) else str(inherited)
                def merge(x):
                    return str(x).replace('$(inherited)', inherited).replace('${inherited}', inherited)
                values[name] = [merge(x) for x in value] if isinstance(value, list) else merge(value)
    values['ANTHROPIC_OAUTH_IDENTIFIER_PROMPT'] = os.environ.get(
        'ANTHROPIC_OAUTH_IDENTIFIER_PROMPT', values.get('ANTHROPIC_OAUTH_IDENTIFIER_PROMPT', ''))
    variables = {'SRCROOT': str(project.base), 'SOURCE_ROOT': str(project.base),
                 'PROJECT_DIR': str(project.base), 'TARGET_NAME': target['name'],
                 'CONFIGURATION': configuration, 'SDKROOT': str(sdk), 'CURRENT_ARCH': 'arm64'}
    def expand(text, stack=()):
        def subst(match):
            key = match[1] or match[2]
            need(':' not in key and key not in stack, 'unsupported/cyclic build variable: ' + key)
            if key in variables:
                return variables[key]
            need(key in values, 'unresolved build variable: ' + key)
            val = values[key]
            return expand(' '.join(val) if isinstance(val, list) else str(val), stack + (key,))
        result = re.sub(r'\$\(([^)]+)\)|\$\{([^}]+)\}', subst, str(text))
        need('$(' not in result and '${' not in result, 'unresolved expression: ' + result)
        return result
    values = {key: [expand(x) for x in val] if isinstance(val, list) else expand(val)
              for key, val in values.items()}
    values['PRODUCT_MODULE_NAME'] = values.get('PRODUCT_MODULE_NAME', re.sub(r'\W', '_', values['PRODUCT_NAME']))
    for key in values:
        need(key in HANDLED_SETTINGS or key in IGNORED_SETTINGS or key.startswith(('CLANG_WARN_', 'GCC_WARN_', 'INFOPLIST_KEY_')),
             'unsupported build setting %s in %s' % (key, target['name']))
    need(values.get('SDKROOT') in ('iphoneos', str(sdk)), 'only iphoneos SDKROOT is supported')
    values['SDKROOT'] = str(sdk)
    need(values.get('SWIFT_COMPILATION_MODE', 'wholemodule') == 'wholemodule', 'only wholemodule Swift compilation supported')
    need('arm64' not in words(values.get('EXCLUDED_ARCHS', '')), 'device arm64 is excluded')
    for key in ('ARCHS', 'VALID_ARCHS'):
        need(not values.get(key) or 'arm64' in words(values[key]), key + ' does not allow arm64')
    return values


def words(value):
    # Xcode list elements are already individual arguments, including paths with spaces.
    return [x for x in value if x] if isinstance(value, list) else shlex.split(str(value))


def resource_context(target, settings):
    keys = ('IPHONEOS_DEPLOYMENT_TARGET', 'TARGETED_DEVICE_FAMILY', 'PRODUCT_MODULE_NAME')
    return {'target': target['name'], 'configuration': 'Release', 'platform': 'iphoneos',
            'settings': {k: v for k, v in settings.items() if k in keys or k.startswith('ASSETCATALOG_')}}


def macho(data, label, expected_type=None, max_os=None):
    need(len(data) >= 32 and data[:4] == b'\xcf\xfa\xed\xfe',
         'expected thin little-endian arm64 Mach-O: ' + label)
    _, cpu, subtype, kind, count, size, _, _ = struct.unpack_from('<8I', data)
    need(cpu == 0x100000c and (subtype & 0xffffff) in (0, 1), 'not arm64/arm64v8: ' + label)
    need(kind in (1, 2, 6, 8) and (expected_type is None or kind == expected_type), 'unexpected Mach-O filetype: ' + label)
    end, offset, minimum = 32 + size, 32, None
    need(end <= len(data) and count < 100000, 'truncated Mach-O commands: ' + label)
    for _ in range(count):
        need(offset + 8 <= end, 'truncated load command: ' + label)
        cmd, length = struct.unpack_from('<II', data, offset)
        need(length >= 8 and offset + length <= end, 'invalid load command: ' + label)
        if cmd == 0x32:
            need(length >= 24, 'truncated LC_BUILD_VERSION: ' + label)
            platform, minimum = struct.unpack_from('<II', data, offset + 8)
            need(platform == 2, 'non-iOS-device platform: ' + label)
        elif cmd in (0x24, 0x25, 0x2f, 0x30):
            need(cmd == 0x25 and length >= 16, 'non-iOS platform: ' + label)
            minimum = struct.unpack_from('<I', data, offset + 8)[0]
        offset += length
    need(minimum is not None, 'no iOS platform/minOS load command: ' + label)
    if max_os is not None:
        parts = [int(x) for x in max_os.split('.')]
        version = sum(x << shift for x, shift in zip((parts + [0, 0])[:3], (16, 8, 0)))
        need(minimum <= version, 'dependency minOS exceeds target %s: %s' % (max_os, label))
    return kind


def archive(path, forbidden, max_os):
    data = path.read_bytes()
    need(data.startswith(b'!<arch>\n'), 'not an ar archive (thin/bitcode unsupported): ' + str(path))
    offset, count = 8, 0
    while offset < len(data):
        need(offset + 60 <= len(data), 'truncated archive: ' + str(path))
        header = data[offset:offset + 60]
        need(header[58:60] == b'`\n', 'invalid ar header: ' + str(path))
        try:
            length = int(header[48:58])
        except ValueError as error:
            raise BuildError('invalid ar member length: ' + str(path)) from error
        need(length >= 0 and offset + 60 + length <= len(data), 'truncated ar member: ' + str(path))
        body = data[offset + 60:offset + 60 + length]
        name = header[:16].decode('ascii').strip().rstrip('/')
        if name.startswith('#1/'):
            size = int(name[3:]); name = body[:size].rstrip(b'\0').decode(); body = body[size:]
        if name not in ('', '/', '__.SYMDEF', '__.SYMDEF SORTED') and not name.startswith('__.SYMDEF'):
            need(Path(name).stem not in forbidden, 'cached app source object forbidden: %s(%s)' % (path, name))
            need(b'$s5Minis' not in body and b'\0_main\0' not in body, 'cached application code/entry point forbidden: ' + str(path))
            macho(body, '%s(%s)' % (path, name), 1, max_os)
            count += 1
        offset += 60 + length + (length % 2)
    need(count > 0, 'empty dependency archive: ' + str(path))


def safe_artifact(path):
    """No app bundles, loose objects, or target Swift modules anywhere in a cache artifact."""
    items = [path] if path.is_file() else [path] + list(path.rglob('*'))
    for p in items:
        need(not p.is_symlink(), 'cache symlink unsupported: ' + str(p))
        need(p.suffix not in ('.app', '.appex', '.o', '.obj', '.bc'), 'application/object artifact forbidden: ' + str(p))
        need(p.name not in ('Minis', 'ZengniuMinis', 'Minis-Swift.h', 'Minis.swiftmodule', 'Minis.swiftdoc', 'ZengniuMinis-Swift.h', 'ZengniuMinis.swiftmodule', 'ZengniuMinis.swiftdoc'), 'cached Minis code forbidden: ' + str(p))
        if p.is_file():
            with p.open('rb') as stream:
                head = stream.read(32)
            if head[:4] == b'\xcf\xfa\xed\xfe':
                need(len(head) >= 16 and struct.unpack_from('<I', head, 12)[0] == 6,
                     'only dependency dylibs may be cached outside archives: ' + str(p))


class Cache:
    def __init__(self, path, pin, root, project, targets, sdk, tools):
        need(pin, '--cache-sha256 is required: pin a reviewed cache manifest, do not trust an arbitrary cache')
        verify_hash(path, pin)
        self.data = json.loads(path.read_text())
        self.base, self.root = path.parent.resolve(), root
        data = self.data
        need(data.get('schemaVersion') == 1 and data.get('configuration') == 'Release' and
             data.get('platform') == 'iphoneos' and data.get('architecture') == 'arm64', 'cache must be v1 Release/iphoneos/arm64')
        verify_hash(project.path, data.get('projectSha256'))
        verify_hash(sdk / 'SDKSettings.plist', data.get('sdkSettingsSha256'))
        for name, tool in tools.items():
            verify_hash(tool, data.get('toolchain', {}).get(name + 'Sha256'))
        self.modules, self.aliases, self.verified = {}, {}, set()
        self.provenance = {}
        self.target_names = {t['name'] for t in targets}
        self.forbidden = {Path(p).stem for t in targets for entry in t['sources'] for p in entry['paths']}
        self.forbidden.update(t['name'] for t in targets)
        for module in data.get('modules', []):
            ident = module['id']
            need(ident not in self.modules and re.fullmatch(r'[A-Za-z0-9_.+-]+', ident), 'duplicate/invalid module id: ' + ident)
            need(module.get('kind') in ('native', 'package'), 'module kind must be native or package: ' + ident)
            roots = module.get('sourceRoots', [])
            need(roots and module.get('inputs'), 'module requires sourceRoots and build-recipe inputs: ' + ident)
            for entry in roots + module['inputs']:
                p = Path(entry['path'])
                p = p if p.is_absolute() else checked_path(root, entry['path'])
                need(not inside(p.resolve(), project.base.resolve()), 'application source in dependency provenance: ' + str(p))
                verify_hash(p, entry.get('sha256'))
                self.provenance[str(p.resolve())] = entry['sha256']
            for entry in roots:
                p = Path(entry['path']); p = p if p.is_absolute() else root / p
                need(p.is_dir() and any(x.suffix in ('.swift', '.c', '.m', '.mm', '.cpp', '.go', '.s', '.S') for x in p.rglob('*') if '.git' not in x.parts),
                     'dependency sourceRoot contains no sources: ' + str(p))
            if module['kind'] == 'native':
                # Native aliases must describe this repository's declared dependencies.
                provided = module.get('provides', [])
                need(provided and all(x.startswith(('native:deps/', 'library:ish', 'library:fakefs')) for x in provided),
                     'native cache has an undeclared provider: ' + ident)
                need(all(inside((Path(x['path']) if Path(x['path']).is_absolute() else root / x['path']).resolve(), root / 'deps') for x in roots),
                     'native sourceRoots must be dependency sources under deps/: ' + ident)
                need(any(inside((Path(x['path']) if Path(x['path']).is_absolute() else root / x['path']).resolve(), root / 'deps') and Path(x['path']).suffix == '.sh' for x in module['inputs']),
                     'native provenance must hash its deps/build_*.sh recipe: ' + ident)
                need(module.get('producer') and module.get('recipeSha256') == digest(canonical(module['producer'])),
                     'native producer recipe/flags digest missing or mismatched: ' + ident)
            need(module.get('linkInputs'), 'module has no dependency link inputs: ' + ident)
            self.modules[ident] = module
            for alias in module.get('provides', []):
                need(alias not in self.aliases, 'ambiguous cache provider for ' + alias)
                self.aliases[alias] = ident
        self.packages = {x['product']: x for t in targets for x in t['packages']}
        for product, package in self.packages.items():
            ident = self.aliases.get('package:' + product)
            need(ident is not None, 'missing prepared package product: ' + product)
            module = self.modules[ident]
            need(module['kind'] == 'package', 'package product supplied by non-package module: ' + product)
            provenance = module.get('package', {})
            need(provenance.get('referenceSha256') == digest(canonical(package['package'])), 'package reference/requirement mismatch: ' + product)
            need(re.fullmatch('[0-9a-f]{40}|[0-9a-f]{64}', provenance.get('revision', '')), 'missing pinned package revision: ' + product)
            ref = package['package']
            if ref['isa'] == 'XCLocalSwiftPackageReference':
                expected = (project.base / ref['relativePath']).resolve()
                need(any((Path(x['path']) if Path(x['path']).is_absolute() else root / x['path']).resolve() == expected for x in module['sourceRoots']),
                     'local package cache must hash its actual project source root: ' + product)
            else:
                need(provenance.get('repositoryURL') == ref['repositoryURL'], 'package URL mismatch: ' + product)
                requirement = ref.get('requirement', {})
                if requirement.get('kind') == 'exactVersion':
                    need(provenance.get('version') == requirement['version'], 'package exactVersion mismatch: ' + product)
        self.resources = data.get('compiledResources', [])

    def artifact(self, entry):
        p = checked_path(self.base, entry['path'])
        if str(p) not in self.verified:
            verify_hash(p, entry.get('sha256')); safe_artifact(p); self.verified.add(str(p))
        else:
            verify_hash(p, entry.get('sha256'))
        for item in [p] + (list(p.rglob('*')) if p.is_dir() else []):
            need(not any(item.name == name or item.name.startswith(name + '.') or item.name == name + '-Swift.h' for name in self.target_names),
                 'target code/module cannot come from cache: ' + str(item))
        return p

    def closure(self, aliases):
        ordered, visiting = [], set()
        def visit(ident):
            need(ident in self.modules, 'missing transitive cache module: ' + ident)
            if ident in ordered:
                return
            need(ident not in visiting, 'cache module dependency cycle: ' + ident)
            visiting.add(ident)
            for dep in self.modules[ident].get('dependencies', []):
                visit(dep)
            visiting.remove(ident); ordered.append(ident)
        for alias in aliases:
            need(alias in self.aliases, 'missing prepared dependency provider: ' + alias)
            visit(self.aliases[alias])
        return [self.modules[x] for x in ordered]


class Driver:
    def __init__(self, args):
        self.args = args
        self.root = args.root.resolve()
        self.project = load_project(self.root)
        self.targets = self.project.inventory('Minis', 'Release')
        need(not self.project.issues, 'unsupported project graph: ' + '; '.join(self.project.issues))
        need([t['name'] for t in self.targets] == ['MinisShare', 'AgentWidgetExtension', 'MinisFileProvider', 'Minis'],
             'target closure changed; review the new graph before using this driver')
        self.sdk = args.sdk.resolve()
        need((self.sdk / 'SDKSettings.plist').is_file(), 'missing iPhoneOS SDKSettings.plist: ' + str(self.sdk))
        self.tools = {}
        for name in ('swiftc', 'clang', 'clangxx'):
            text = getattr(args, name)
            candidate = shutil.which(text) if '/' not in text else text
            need(candidate and Path(candidate).is_file(), 'missing device tool %s: %s' % (name, text))
            self.tools[name] = Path(candidate).resolve()
            need(os.access(self.tools[name], os.X_OK), 'tool is not executable: ' + str(candidate))
        need(args.cache.is_file(), 'missing prepared dependency/resource manifest: ' + str(args.cache))
        self.cache = Cache(args.cache.resolve(), args.cache_sha256, self.root, self.project,
                           self.targets, self.sdk, self.tools)
        self.output = args.output.absolute()
        need(not self.output.exists(), 'output must be a new directory (no stale build reuse): ' + str(self.output))
        need(not inside(self.output.resolve(), self.root) and not inside(self.output.resolve(), self.cache.base),
             'output must be outside source and prepared cache roots')
        self.commands, self.writes, self.copies, self.inputs, self.target_reports = [], [], [], {}, []
        self.destinations = set()
        self.settings = {t['name']: evaluated_settings(self.project, t, 'Release', self.sdk) for t in self.targets}
        self.input(self.project.path)
        self.input(args.cache.resolve())
        self.inputs.update(self.cache.provenance)
        self.input(self.sdk / 'SDKSettings.plist')
        for tool in self.tools.values():
            self.input(tool)
        self.input(self.root / 'tools/minis-compile.py')
        self.input(self.root / 'tools/apelin-preflight.py')
        for t in self.targets:
            for owner in (self.project.project, self.project.objects[t['id']]):
                conf = self.project.config(owner, 'Release')
                if conf.get('baseConfigurationReference'):
                    for path in self.project.file(conf['baseConfigurationReference']):
                        self.input(Path(path))
        for target in self.targets:
            self.plan_target(target)
        self.plan_extension_copies()

    def input(self, path):
        path = path.resolve()
        self.inputs[str(path)] = tree_hash(path)

    def write(self, path, content):
        need(str(path) not in self.destinations, 'output collision: ' + str(path))
        self.destinations.add(str(path)); self.writes.append((path, content))

    def copy(self, source, dest):
        need(not dest.exists() and str(dest) not in self.destinations, 'resource/embed output collision: ' + str(dest))
        self.destinations.add(str(dest)); self.copies.append((source, dest))

    def command(self, phase, argv, outputs):
        self.commands.append({'phase': phase, 'argv': [str(x) for x in argv],
                              'outputs': [str(x) for x in outputs]})

    def source_path(self, text):
        p = Path(text).resolve()
        need(inside(p, self.root), 'source/resource outside merged source root: ' + str(p))
        return p

    def alias_for(self, text):
        if text.startswith('$SDKROOT/'):
            return None
        p = Path(text).resolve()
        need(inside(p, self.root), 'unresolved dependency path: ' + text)
        return 'native:' + p.relative_to(self.root).as_posix()

    def flags(self, settings):
        flags = []
        for text in words(settings.get('OTHER_LDFLAGS', '')):
            flags.append(text)
        aliases, force = [], set()
        index = 0
        while index < len(flags):
            token = flags[index]
            if token == '-force_load':
                index += 1; need(index < len(flags), '-force_load has no archive')
                alias = self.alias_for(flags[index]); aliases.append(alias); force.add(alias)
            elif token.startswith('-l') and len(token) > 2:
                aliases.append('library:' + token[2:])
            else:
                raise BuildError('unsupported OTHER_LDFLAGS token (declare dependency metadata instead): ' + token)
            index += 1
        return aliases, force

    def generated(self, target, build):
        paths = {}
        for script in target['scripts']:
            name = script['name']
            need(SCRIPT_HASHES.get(name) == digest(script['script'].encode()),
                 'unsupported/changed Xcode script; port it explicitly: ' + name)
            if name == 'Generate Provider Customization':
                value = self.settings[target['name']]['ANTHROPIC_OAUTH_IDENTIFIER_PROMPT']
                # Swift, unlike JSON, uses \\u{...}; escape controls without changing Unicode.
                literal = ''.join('\\\\' if c == '\\' else '\\"' if c == '"' else
                                  '\\u{%x}' % ord(c) if ord(c) < 32 or ord(c) == 127 else c for c in value)
                content = ('// Generated at build time from ANTHROPIC_OAUTH_IDENTIFIER_PROMPT\n'
                           '// (Configs/ProviderCustomization.xcconfig). DO NOT EDIT, DO NOT COMMIT.\n'
                           'enum ProviderCustomizationGenerated {\n'
                           '    static let anthropicOAuthIdentifierPrompt = "' + literal + '"\n}\n')
                filename = 'ProviderCustomizationGenerated.swift'
            elif name == 'Generate Debug Skill':
                content = ('#if DEBUG\nenum DebugSkillGenerated {\n'
                           '    static let skillMarkdownB64 = ""\n'
                           '    static let clientPythonB64 = ""\n'
                           '    static let clientNodeB64 = ""\n'
                           '    static let clientBashB64 = ""\n}\n#endif\n')
                filename = 'DebugSkillGenerated.swift'
                self.input(self.root / 'scripts/gen_debug_skill.sh')
            else:
                # The source phase strips and signs a third-party framework. This unsigned
                # driver preserves the verified original bytes; packager owns strip/sign.
                continue
            original = (self.project.base / 'Generated' / filename).resolve()
            dest = build / 'Generated' / filename
            self.write(dest, content.encode()); paths[original] = dest
        return paths

    def resources(self, target, settings, bundle, swift_sources):
        compiled = []
        for entry in target['resources']:
            need(not entry.get('settings'), 'resource per-file settings unsupported: ' + str(entry))
            for text in entry['paths']:
                path = self.source_path(text)
                if path.suffix in COMPILED:
                    need(path.exists(), 'missing compiled-resource source: ' + str(path))
                    compiled.append(path)
                else:
                    need(path.exists(), 'missing raw resource: %s (prepare exact source/cache before building)' % path)
                    self.input(path)
                    dest = bundle / path.name
                    # Variant resources preserve their localization directory.
                    if path.parent.suffix == '.lproj':
                        dest = bundle / path.parent.name / path.name
                    self.copy(path, dest)
        if not compiled:
            return {}
        name = target['name']
        matches = [x for x in self.cache.resources if x.get('target') == name]
        need(len(matches) == 1, 'need exactly one compiledResources record for ' + name)
        record = matches[0]
        expected = {p.relative_to(self.root).as_posix(): tree_hash(p) for p in compiled}
        need(record.get('inputs') == expected, 'compiled resources do not match ALL current source hashes for ' + name)
        context = resource_context(target, settings)
        need(record.get('contextSha256') == digest(canonical(context)), 'compiled-resource target/settings mismatch: ' + name)
        need(record.get('producer') and record.get('outputs'), 'compiled resources require producer and outputs: ' + name)
        for path in compiled:
            self.input(path)
        outputs = []
        for entry in record['outputs']:
            source = self.cache.artifact(entry)
            dest = bundle / relative_path(entry['destination'])
            need(dest.name not in ('Info.plist', target['name']) and not any(x in ('Frameworks', 'PlugIns', '_CodeSignature') for x in dest.relative_to(bundle).parts),
                 'compiled resource cannot replace code/identity: ' + str(dest))
            self.copy(source, dest); outputs.append(entry['destination'])
        for path in compiled:
            if path.suffix == '.xcassets':
                need('Assets.car' in outputs, 'xcassets cache must emit Assets.car: ' + name)
            elif path.suffix in ('.storyboard', '.xib'):
                suffix = '.storyboardc' if path.suffix == '.storyboard' else '.nib'
                need(any(Path(x).name == path.stem + suffix for x in outputs), 'missing compiled interface: ' + str(path))
            elif path.suffix in ('.strings', '.stringsdict'):
                need(path.parent.name + '/' + path.name in outputs, 'missing compiled localized strings: ' + str(path))
            elif path.suffix == '.xcstrings':
                catalog = json.loads(path.read_text())
                locales = {catalog.get('sourceLanguage', 'en')}
                for value in catalog.get('strings', {}).values():
                    locales.update(value.get('localizations', {}))
                for locale in locales:
                    need(any(x.startswith(locale + '.lproj/') and Path(x).name in (path.stem + '.strings', path.stem + '.stringsdict') for x in outputs),
                         'missing compiled string catalog locale %s in %s' % (locale, name))
        for entry in record.get('generatedSwiftSources', []):
            source = self.cache.artifact(entry)
            need(source.suffix == '.swift', 'resource generated source must be Swift')
            swift_sources.append(source)
        partial = {}
        for entry in record.get('partialInfoPlists', []):
            path = self.cache.artifact(entry)
            value = plistlib.loads(path.read_bytes())
            need(isinstance(value, dict), 'resource partial plist is not a dictionary: ' + str(path))
            deep_merge(partial, value)
        if any(p.suffix == '.xcassets' for p in compiled) and settings.get('ASSETCATALOG_COMPILER_APPICON_NAME'):
            need(partial.get('CFBundleIcons'), 'asset catalog cache missing app icon partial Info.plist')
        return partial

    def plist(self, target, settings, partial, bundle):
        path = self.source_path(str(self.project.base / settings['INFOPLIST_FILE']))
        self.input(path)
        info = plistlib.loads(path.read_bytes())
        def expand(value):
            if isinstance(value, str):
                def sub(match):
                    key = match[1] or match[2]
                    need(key in settings, 'unresolved Info.plist variable: ' + key)
                    return settings[key]
                value = re.sub(r'\$\(([^)]+)\)|\$\{([^}]+)\}', sub, value)
                need('$(' not in value and '${' not in value, 'unresolved Info.plist value: ' + value)
            elif isinstance(value, list):
                return [expand(x) for x in value]
            elif isinstance(value, dict):
                return {k: expand(v) for k, v in value.items()}
            return value
        info = expand(info)
        for key, value in settings.items():
            if not key.startswith('INFOPLIST_KEY_'):
                continue
            key = key[len('INFOPLIST_KEY_'):]
            if key.endswith('_Generation'):
                if key == 'UIApplicationSceneManifest_Generation' and value == 'YES':
                    info.setdefault('UIApplicationSceneManifest', {'UIApplicationSupportsMultipleScenes': False})
                elif value != 'NO':
                    raise BuildError('unsupported automatic plist generation: ' + key)
            elif key.startswith('UISupportedInterfaceOrientations_'):
                device = key.rsplit('_', 1)[1]
                info['UISupportedInterfaceOrientations' + ('~ipad' if device == 'iPad' else '')] = words(value)
            else:
                info[key] = True if value == 'YES' else False if value == 'NO' else value
        deep_merge(info, partial)
        identity = {'CFBundleIdentifier': settings['PRODUCT_BUNDLE_IDENTIFIER'],
                    'CFBundleExecutable': settings['PRODUCT_NAME'], 'CFBundleName': settings['PRODUCT_NAME'],
                    'CFBundlePackageType': 'APPL' if target['name'] == 'Minis' else 'XPC!',
                    'CFBundleShortVersionString': settings['MARKETING_VERSION'],
                    'CFBundleVersion': settings['CURRENT_PROJECT_VERSION'], 'CFBundleInfoDictionaryVersion': '6.0',
                    'CFBundleSupportedPlatforms': ['iPhoneOS'], 'LSRequiresIPhoneOS': True,
                    'MinimumOSVersion': settings['IPHONEOS_DEPLOYMENT_TARGET'],
                    'UIDeviceFamily': [int(x) for x in settings['TARGETED_DEVICE_FAMILY'].split(',')]}
        for key, value in identity.items():
            if key in partial:
                need(partial[key] == value, 'resource plist attempts to override identity: ' + key)
        info.update(identity)
        self.write(bundle / 'Info.plist', plistlib.dumps(info, fmt=plistlib.FMT_BINARY, sort_keys=True))
        return info

    def plan_target(self, target):
        name = target['name']; settings = self.settings[name]
        product = settings['PRODUCT_NAME']; module_name = settings['PRODUCT_MODULE_NAME']
        need(re.fullmatch(r'[A-Za-z_][A-Za-z_0-9]*', module_name), 'invalid Swift module name: ' + module_name)
        need(product == name or (name == 'Minis' and product == 'ZengniuMinis' and module_name == 'Minis'),
             'custom PRODUCT_NAME needs explicit embedding support: ' + product)
        bundle = self.output / 'products' / (product + ('.app' if name == 'Minis' else '.appex'))
        build = self.output / 'objects' / name
        generated = self.generated(target, build)
        swift_sources, native_sources, per_file = [], [], {}
        aliases, force = self.flags(settings)
        aliases.extend('package:' + x['product'] for x in target['packages'])
        system = []
        for entry in target['frameworks']:
            need(not entry.get('settings'), 'framework per-file settings unsupported: ' + str(entry))
            if entry.get('productRef'):
                obj = self.project.objects[entry['productRef']]
                aliases.append('package:' + obj['productName'])
            for text in entry['paths']:
                if text.startswith('$SDKROOT/'):
                    path = self.sdk / text[len('$SDKROOT/'):]
                    need(path.exists(), 'missing system link dependency: ' + str(path))
                    system += ['-framework', path.stem] if path.suffix == '.framework' else [str(path)]
                else:
                    aliases.append(self.alias_for(text))
        for entry in target['sources']:
            raw = self.project.objects.get(entry.get('buildFile'), {})
            filters = raw.get('platformFilters', [raw['platformFilter']] if raw.get('platformFilter') else [])
            if filters and 'ios' not in filters:
                continue
            for text in entry['paths']:
                original = self.source_path(text)
                source = generated.get(original, original)
                if source == original:
                    need(source.is_file(), 'missing target source: ' + str(source)); self.input(source)
                need(source.suffix in ('.swift', '.m', '.mm', '.c', '.cc', '.cpp', '.cxx'),
                     'unsupported source language: ' + str(source))
                need(set(entry.get('settings', {})) <= {'COMPILER_FLAGS'}, 'unsupported per-file compiler settings: ' + str(entry))
                per_file[source] = words(entry.get('settings', {}).get('COMPILER_FLAGS', ''))
                if source.suffix == '.swift':
                    need(not per_file[source], 'per-file Swift flags conflict with WMO: ' + str(source))
                    swift_sources.append(source)
                else:
                    native_sources.append(source)
        need(swift_sources, 'no Swift source in ' + name)
        partial = self.resources(target, settings, bundle, swift_sources)
        modules = self.cache.closure(list(dict.fromkeys(aliases)))
        include_paths, framework_paths, link = [], [], []
        # Include only target source directories and declared headers, never compile a glob.
        include_paths.extend(sorted({p.parent for p in swift_sources + native_sources if inside(p, self.root)}))
        for entry in target['headers']:
            for text in entry['paths']:
                path = self.source_path(text); self.input(path); include_paths.append(path.parent)
        # Header search within source directories mirrors Xcode's generated header map.
        for p in include_paths[:]:
            if p.is_dir():
                for header in sorted(p.glob('*.h')):
                    self.input(header)
        for text in words(settings.get('HEADER_SEARCH_PATHS', [])):
            path = Path(text).resolve()
            if path.is_dir():
                include_paths.append(path); self.input(path)
            else:
                need(inside(path, self.root / 'deps') or inside(path, self.root / 'build'),
                     'missing source header search directory: ' + text)
                need(any(m.get('includePaths') for m in modules), 'missing native include cache for ' + text)
        for text in words(settings.get('SWIFT_INCLUDE_PATHS', [])):
            path = Path(text).resolve(); need(path.is_dir(), 'missing Swift include path: ' + text)
            include_paths.append(path); self.input(path)
        for text in words(settings.get('FRAMEWORK_SEARCH_PATHS', [])):
            path = Path(text).resolve()
            if path.is_dir():
                # Native frameworks are ALWAYS selected from the verified manifest, not
                # from unreviewed build/deps framework directories.
                need(inside(path, self.root), 'external framework setting unsupported: ' + text)
        embeds, package_bundles, seen_links = [], [], set()
        force_names = {Path(x[len('native:'):]).name for x in force if x.startswith('native:')}
        forced = set()
        for module in reversed(modules):
            for field, dest in (('includePaths', include_paths), ('frameworkPaths', framework_paths)):
                for entry in module.get(field, []):
                    path = self.cache.artifact(entry)
                    need(path.is_dir(), field + ' entry must be directory: ' + str(path)); dest.append(path)
            for entry in module['linkInputs']:
                path = self.cache.artifact(entry)
                if str(path) in seen_links:
                    continue
                seen_links.add(str(path))
                kind = entry.get('kind')
                binary = path
                if kind == 'framework':
                    need(path.suffix == '.framework' and path.is_dir(), 'expected selected device .framework: ' + str(path))
                    binary = path / path.stem
                    framework_paths.append(path.parent)
                need(binary.is_file(), 'missing dependency binary: ' + str(binary))
                head = binary.read_bytes()[:8]
                is_archive = head == b'!<arch>\n'
                if is_archive:
                    archive(binary, self.cache.forbidden, settings['IPHONEOS_DEPLOYMENT_TARGET'])
                else:
                    macho(binary.read_bytes(), str(binary), 6, settings['IPHONEOS_DEPLOYMENT_TARGET'])
                need(kind in ('archive', 'framework', 'dylib'), 'invalid linkInputs kind: ' + str(kind))
                need(kind != 'archive' or is_archive, 'archive link input is not an archive: ' + str(path))
                need(kind != 'dylib' or not is_archive, 'dylib link input is not a dylib: ' + str(path))
                if path.name in force_names:
                    need(is_archive, '-force_load requires a static archive: ' + str(path))
                    link += ['-Xlinker', '-force_load', '-Xlinker', str(binary)]; forced.add(path.name)
                elif kind == 'framework':
                    link += ['-framework', path.stem]
                else:
                    link.append(str(path))
                if not is_archive:
                    need(entry.get('embed') is True, 'device dependency dylib/framework must be embedded: ' + str(path))
                    embeds.append(path)
                else:
                    need(not entry.get('embed'), 'static archive/framework cannot be embedded: ' + str(path))
            for framework in module.get('systemFrameworks', []):
                need(re.fullmatch('[A-Za-z0-9_]+', framework) and (self.sdk / 'System/Library/Frameworks' / (framework + '.framework')).is_dir(),
                     'missing/invalid SDK framework: ' + framework)
                link += ['-framework', framework]
            for library in module.get('systemLibraries', []):
                need(re.fullmatch('[A-Za-z0-9_+.-]+', library) and (self.sdk / 'usr/lib' / ('lib' + library + '.tbd')).is_file(),
                     'missing/invalid SDK library: ' + library)
                link.append('-l' + library)
            for entry in module.get('packageBundles', []):
                path = self.cache.artifact(entry)
                need(path.suffix == '.bundle' and path.is_dir(), 'package resource must be a .bundle: ' + str(path))
                package_bundles.append(path)
        need(force_names == forced, 'missing force-loaded iSH archive(s): ' + ', '.join(sorted(force_names - forced)))
        for path in dict.fromkeys(embeds):
            self.copy(path, bundle / 'Frameworks' / path.name)
        for path in dict.fromkeys(package_bundles):
            self.copy(path, bundle / path.name)
        includes = list(dict.fromkeys(include_paths)); frameworks = list(dict.fromkeys(framework_paths))
        include_args = [arg for p in includes for arg in ('-I', str(p))]
        framework_args = [arg for p in frameworks for arg in ('-F', str(p))]
        triple = 'arm64-apple-ios' + settings['IPHONEOS_DEPLOYMENT_TARGET']
        extension = name != 'Minis'
        definitions = words(settings.get('GCC_PREPROCESSOR_DEFINITIONS', []))
        if settings.get('ENABLE_NS_ASSERTIONS') == 'NO':
            definitions.append('NS_BLOCK_ASSERTIONS=1')
        if settings.get('ENABLE_STRICT_OBJC_MSGSEND') == 'YES':
            definitions.append('OBJC_OLD_DISPATCH_PROTOTYPES=0')
        c_args = ['-target', triple, '-isysroot', str(self.sdk), '-fblocks', '-fPIC',
                  '-fmodules-cache-path=' + str(build / 'ClangModuleCache')] + include_args + framework_args
        c_args += ['-D' + x for x in definitions]
        if settings.get('CLANG_ENABLE_MODULES') == 'YES':
            c_args += ['-fmodules']
        if settings.get('GCC_NO_COMMON_BLOCKS') == 'YES':
            c_args += ['-fno-common']
        if extension:
            c_args += ['-fapplication-extension']
        c_opt = settings.get('GCC_OPTIMIZATION_LEVEL', 's')
        need(c_opt in ('0', '1', '2', '3', 's', 'fast'), 'unsupported GCC_OPTIMIZATION_LEVEL: ' + c_opt)
        c_args.append('-O' + c_opt)
        swift_object = build / (module_name + '.o'); swift_header = build / (module_name + '-Swift.h')
        swift_module = build / (module_name + '.swiftmodule')
        swift = [self.tools['swiftc'], '-target', triple, '-sdk', self.sdk,
                 '-module-name', module_name, '-swift-version', settings.get('SWIFT_VERSION', '5.0').split('.')[0],
                 '-parse-as-library', '-whole-module-optimization', '-emit-object',
                 '-emit-module', '-emit-module-path', swift_module,
                 '-emit-objc-header', '-emit-objc-header-path', swift_header,
                 '-module-cache-path', build / 'SwiftModuleCache', '-num-threads', '1']
        opt = settings.get('SWIFT_OPTIMIZATION_LEVEL', '-O')
        need(opt in ('-Onone', '-O', '-Osize', '-Ounchecked'), 'unsupported Swift optimization: ' + opt)
        swift += [opt] + include_args + framework_args
        for condition in words(settings.get('SWIFT_ACTIVE_COMPILATION_CONDITIONS', [])):
            need(condition != 'DEBUG', 'Release target unexpectedly enables DEBUG')
            swift += ['-D', condition]
        # Swift's ClangImporter must see the same ObjC/C preprocessor conditions.
        for flag in ['-fblocks'] + ['-D' + x for x in definitions]:
            swift += ['-Xcc', flag]
        for path in includes:
            swift += ['-Xcc', '-I' + str(path)]
        if settings.get('CLANG_ENABLE_OBJC_ARC') == 'YES':
            swift += ['-Xcc', '-fobjc-arc']
        if extension:
            swift += ['-application-extension']
        if settings.get('SWIFT_OBJC_BRIDGING_HEADER'):
            bridge = self.source_path(settings['SWIFT_OBJC_BRIDGING_HEADER']); self.input(bridge)
            swift += ['-import-objc-header', bridge]
        extra_swift = words(settings.get('OTHER_SWIFT_FLAGS', ''))
        need(not extra_swift, 'OTHER_SWIFT_FLAGS requires explicit driver support: ' + repr(extra_swift))
        swift += swift_sources + ['-o', swift_object]
        self.command(name + ':swift', swift, [swift_object, swift_header, swift_module])
        objects = [swift_object]
        for index, source in enumerate(native_sources):
            suffix = source.suffix; objc = suffix in ('.m', '.mm'); cxx = suffix in ('.mm', '.cc', '.cpp', '.cxx')
            obj = build / ('%04d-%s.o' % (index, source.stem))
            language = {'.m': 'objective-c', '.mm': 'objective-c++', '.c': 'c'}.get(suffix, 'c++')
            argv = [self.tools['clangxx' if cxx else 'clang']] + c_args + ['-I', str(build), '-x', language]
            argv += ['-std=' + settings.get('CLANG_CXX_LANGUAGE_STANDARD', 'gnu++20')] if cxx else ['-std=' + settings.get('GCC_C_LANGUAGE_STANDARD', 'gnu17')]
            if cxx:
                argv += ['-stdlib=libc++']
            if objc:
                argv += ['-fobjc-arc' if settings.get('CLANG_ENABLE_OBJC_ARC') == 'YES' else '-fno-objc-arc']
                if settings.get('CLANG_ENABLE_OBJC_WEAK') == 'YES':
                    argv += ['-fobjc-weak']
                argv += ['-fobjc-exceptions']
            extra = words(settings.get('OTHER_CPLUSPLUSFLAGS' if cxx else 'OTHER_CFLAGS', '')) + per_file[source]
            need(all(x in ('-fno-objc-arc', '-fobjc-arc', '-w') or x.startswith(('-D', '-W')) for x in extra),
                 'unsupported C/C++ compiler flag: ' + repr(extra))
            argv += extra + ['-c', source, '-o', obj]
            self.command(name + ':clang', argv, [obj]); objects.append(obj)
        executable = bundle / product
        # swiftc links the fresh objects, Swift runtime, ObjC autolinks and C++ runtime.
        argv = [self.tools['swiftc'], '-target', triple, '-sdk', self.sdk, '-emit-executable',
                '-module-name', module_name] + framework_args + objects + link + system + ['-lc++', '-o', executable]
        if extension:
            argv += ['-application-extension', '-Xlinker', '-e', '-Xlinker', '_NSExtensionMain']
        for runpath in words(settings.get('LD_RUNPATH_SEARCH_PATHS', [])):
            need(runpath.startswith('@executable_path/'), 'unsupported runpath: ' + runpath)
            argv += ['-Xlinker', '-rpath', '-Xlinker', runpath]
        self.command(name + ':link', argv, [executable])
        info = self.plist(target, settings, partial, bundle)
        self.target_reports.append({'name': name, 'module': module_name, 'bundle': str(bundle),
                                    'executable': str(executable), 'bundleIdentifier': info['CFBundleIdentifier'],
                                    'deploymentTarget': settings['IPHONEOS_DEPLOYMENT_TARGET'],
                                    'sourceCounts': {'swift': len(swift_sources), 'clang': len(native_sources)},
                                    'dependencyModules': [m['id'] for m in modules]})

    def plan_extension_copies(self):
        products = {x['name']: Path(x['bundle']) for x in self.target_reports}
        for target in self.targets:
            for entry in target['copies']:
                need(entry.get('destination') in ('', None), 'custom copy destination unsupported')
                for text in entry['paths']:
                    if entry['destinationSubfolder'] == '13':
                        need(text.startswith('$BUILT_PRODUCTS_DIR/') and Path(text).suffix == '.appex', 'unsupported extension embed: ' + text)
                        name = Path(text).stem
                        need(name in products, 'extension embed outside source-built closure: ' + text)
                    elif entry['destinationSubfolder'] == '10':
                        alias = self.alias_for(text)
                        need(alias in self.cache.aliases, 'missing framework copy provider: ' + str(alias))
                        # plan_target already embeds verified dynamic linkInputs. Static
                        # frameworks are linked only and intentionally never copied.
                    else:
                        raise BuildError('unsupported PBXCopyFilesBuildPhase destination: ' + str(entry))
        self.extension_products = [products[x['name']] for x in self.targets if x['name'] != 'Minis']

    def plan(self):
        return {'schemaVersion': 1, 'status': 'plan-only', 'built': False, 'signed': False,
                'output': str(self.output), 'targets': self.target_reports, 'commands': self.commands,
                'generatedFiles': [{'path': str(p), 'sha256': digest(data)} for p, data in self.writes],
                'copies': [{'source': str(s), 'destination': str(d)} for s, d in self.copies],
                'inputHashes': self.inputs, 'cacheManifestSha256': self.args.cache_sha256,
                'limitations': ['Dependency caches/resources are verified inputs, not proof of a device build.',
                                'No stripping, signing, installing, .deb packaging, or runtime validation.']}

    def source_inputs(self):
        entries = {}
        for text in self.inputs:
            path = Path(text)
            if not inside(path, self.root):
                continue
            files = [path] if path.is_file() else sorted(p for p in path.rglob('*') if p.is_file() and '.git' not in p.parts)
            for p in files:
                need(not p.is_symlink(), 'source input symlink: ' + str(p))
                entries[p.relative_to(self.root).as_posix()] = tree_hash(p)
        return [{'path': path, 'sha256': value} for path, value in sorted(entries.items())]

    def execute(self):
        # All validation/planning completed before creating a fresh build directory.
        self.output.parent.mkdir(parents=True, exist_ok=True)
        self.output.mkdir(exist_ok=False)
        for path, data in self.writes:
            path.parent.mkdir(parents=True, exist_ok=True); path.write_bytes(data)
        for source, dest in self.copies:
            dest.parent.mkdir(parents=True, exist_ok=True)
            if source.is_dir():
                shutil.copytree(source, dest, symlinks=False)
            else:
                shutil.copy2(source, dest)
        # Cache sources are never used as executable application outputs. Every app
        # executable below is produced by the corresponding fresh link invocation.
        for command in self.commands:
            for text in command['outputs']:
                Path(text).parent.mkdir(parents=True, exist_ok=True)
            print(command['phase'] + ': ' + shlex.join(command['argv']), file=sys.stderr, flush=True)
            try:
                result = subprocess.run(command['argv'], cwd=self.project.base, check=False)
            except OSError as error:
                raise BuildError('%s could not execute: %s' % (command['phase'], error)) from error
            need(result.returncode == 0, '%s failed with exit %d; see compiler diagnostics above' % (command['phase'], result.returncode))
            for text in command['outputs']:
                path = Path(text)
                need(path.is_file() and path.stat().st_size > 0, 'successful command omitted required output: ' + str(path))
                if path.suffix == '.o':
                    target_name = command['phase'].split(':')[0]
                    macho(path.read_bytes(), str(path), 1, self.settings[target_name]['IPHONEOS_DEPLOYMENT_TARGET'])
            if command['phase'].endswith(':link'):
                target_name = command['phase'].split(':')[0]
                macho(Path(command['outputs'][0]).read_bytes(), command['outputs'][0], 2,
                      self.settings[target_name]['IPHONEOS_DEPLOYMENT_TARGET'])
        app = self.output / 'products/ZengniuMinis.app'
        for source in self.extension_products:
            dest = app / 'PlugIns' / source.name
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copytree(source, dest, symlinks=False)
        # Detect source/cache changes during compilation rather than reporting stale
        # success. Pinning is provenance/integrity, not a malicious-producer sandbox.
        for path, expected in self.inputs.items():
            verify_hash(Path(path), expected)
        verify_hash(self.args.cache, self.args.cache_sha256)
        for text in self.cache.verified:
            entries = [e for m in self.cache.modules.values() for key in ('includePaths', 'frameworkPaths', 'linkInputs', 'packageBundles') for e in m.get(key, [])]
            entries += [e for r in self.cache.resources for key in ('outputs', 'generatedSwiftSources', 'partialInfoPlists') for e in r.get(key, [])]
            for entry in entries:
                if checked_path(self.cache.base, entry['path']) == Path(text):
                    verify_hash(Path(text), entry['sha256'])
        outputs = []
        for path in sorted(app.rglob('*')):
            need(not path.is_symlink(), 'symlink in staged app: ' + str(path))
            if path.is_file():
                outputs.append({'path': str(path), 'sha256': tree_hash(path)})
        result = self.plan()
        result.update({'status': 'compiled-unsigned', 'built': True, 'buildAttempted': True,
                       'compilationSucceeded': True, 'app': str(app), 'appPath': str(app),
                       'sourceInputs': self.source_inputs(), 'outputs': outputs,
                       'generatedFiles': [{'path': str(p), 'sha256': digest(data)} for p, data in self.writes]})
        return result


def deep_merge(destination, source):
    for key, value in source.items():
        if isinstance(value, dict) and isinstance(destination.get(key), dict):
            deep_merge(destination[key], value)
        else:
            destination[key] = value


def atomic_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', dir=path.parent, delete=False) as stream:
        temporary = Path(stream.name)
        json.dump(value, stream, indent=2, ensure_ascii=False); stream.write('\n')
    os.replace(temporary, path)


def arguments(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument('--sdk', type=Path, default=Path(os.environ.get('SDKROOT', '/missing/iPhoneOS.sdk')))
    parser.add_argument('--swiftc', default=os.environ.get('SWIFTC', 'swiftc'))
    parser.add_argument('--clang', default=os.environ.get('CC', 'clang'))
    parser.add_argument('--clangxx', default=os.environ.get('CXX', 'clang++'))
    parser.add_argument('--cache', type=Path, required=True, help='prepared cache manifest v1 JSON')
    parser.add_argument('--cache-sha256', required=True, help='independently reviewed manifest SHA256')
    parser.add_argument('--output', type=Path, required=True, help='new build directory, outside source/cache')
    parser.add_argument('--report', type=Path, required=True, help='atomic JSON report outside build output')
    parser.add_argument('--plan', action='store_true', help='validate inputs and print argv; execute nothing')
    parser.add_argument('--configuration', choices=['Release'], default='Release')
    return parser.parse_args(argv)


def main(argv=None):
    args = arguments(argv)
    report = args.report.absolute()
    need(not inside(report.resolve(), args.output.resolve()), '--report must be outside --output')
    need(not inside(report.resolve(), args.root.resolve()), '--report must be outside merged source root')
    need(report.resolve() != args.cache.resolve(), '--report cannot overwrite the cache manifest')
    attempted = False
    # Overwrite any earlier success before examining inputs or executing commands.
    atomic_json(report, {'schemaVersion': 1, 'status': 'validating', 'buildAttempted': False,
                         'compilationSucceeded': False, 'outputs': []})
    try:
        driver = Driver(args)
        if args.plan:
            result = driver.plan()
            result.update({'buildAttempted': False, 'compilationSucceeded': False,
                           'sourceInputs': driver.source_inputs(), 'outputs': []})
        else:
            need(sys.platform == 'darwin' and os.uname().machine in ('arm64', 'aarch64'),
                 'actual execution requires an arm64 iOS device process; use --plan on other hosts')
            # A Darwin arm64 Mac is not a supported build host. Require iOS device
            # runtime evidence, not merely the kernel string shared with macOS.
            need(Path('/System/Library/CoreServices/SystemVersion.plist').is_file(), 'missing iOS SystemVersion.plist')
            os_info = plistlib.loads(Path('/System/Library/CoreServices/SystemVersion.plist').read_bytes())
            need(os_info.get('ProductName') in ('iPhone OS', 'iOS', 'iPadOS'), 'actual execution is restricted to iOS/iPadOS')
            attempted = True
            result = driver.execute()
        atomic_json(report, result)
        print(json.dumps(result, indent=2, ensure_ascii=False))
        return 0
    except (BuildError, KeyError, OSError, ValueError, TypeError) as error:
        failure = {'schemaVersion': 1, 'status': 'failed', 'buildAttempted': attempted,
                   'compilationSucceeded': False, 'built': False, 'outputs': [], 'error': str(error)}
        atomic_json(report, failure)
        print('minis-compile: ' + str(error), file=sys.stderr)
        return 2


if __name__ == '__main__':
    try:
        sys.exit(main())
    except BuildError as error:
        print('minis-compile: ' + str(error), file=sys.stderr)
        sys.exit(2)
