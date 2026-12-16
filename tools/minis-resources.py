#!/usr/bin/env python3
"""Source-read-only, Python-only resource preparation; never an app build.

Public API: compile_catalog(bytes, stem), convert_plist(bytes, kind, format),
make_recipe(root, target, contexts), prepare(root, recipe, pin, output).
Review the canonical recipe SHA256 before prepare. No external commands run.
"""
import argparse
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import sys
import tempfile
import xml.etree.ElementTree as ET

sys.dont_write_bytecode = True
SCHEMA = 'minis.native-resources.v1'
COMPILED = {'.xcstrings', '.strings', '.stringsdict', '.xcassets', '.storyboard', '.xib'}
PLURALS = {'zero', 'one', 'two', 'few', 'many', 'other'}
NUMERIC = re.compile(r'(?:hh|ll|[hljztqL])?[diuoxXfFeEgGaA]$')
REF = re.compile(r'%(?:(\d+)\$)?#@([A-Za-z_][A-Za-z_0-9]*)@')
PRINTF = re.compile(r'%(?:(\d+)\$)?([-+ #0]*)(\d+)?(?:\.(\d+))?(hh|ll|[hljztqL])?([diuoxXfFeEgGaAcCsSp@])')

class ResourceError(ValueError):
    pass

def need(value, message):
    if not value:
        raise ResourceError(message)

def canonical(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':'), allow_nan=False).encode('utf-8')

def sha(data):
    return hashlib.sha256(data).hexdigest()

class UniqueDict(dict):
    def __init__(self, items=(), **kwargs):
        super().__init__()
        for k, v in (items.items() if isinstance(items, dict) else items):
            self[k] = v
        for k, v in kwargs.items():
            self[k] = v
    def __setitem__(self, key, value):
        need(key not in self, 'duplicate dictionary key: ' + repr(key))
        super().__setitem__(key, value)

def json_read(data):
    return json.loads(data, object_pairs_hook=UniqueDict,
                      parse_constant=lambda x: (_ for _ in ()).throw(ResourceError('invalid JSON constant: ' + x)))

def text(value, where):
    need(isinstance(value, str), where + ': expected string')
    try:
        value.encode('utf-8')
    except UnicodeError as exc:
        raise ResourceError(where + ': unpaired Unicode surrogate') from exc
    return value

def keys(value, allowed, where, required=()):
    need(isinstance(value, dict), where + ': expected object')
    need(not set(value) - set(allowed), where + ': unsupported fields ' + repr(sorted(set(value) - set(allowed))))
    need(set(required) <= set(value), where + ': missing ' + repr(sorted(set(required) - set(value))))

def safe_relative(value):
    need(isinstance(value, str) and value and '\\' not in value and '\x00' not in value,
         'invalid relative path: ' + repr(value))
    p = Path(value)
    need(not p.is_absolute() and all(x not in ('', '.', '..') for x in value.split('/')),
         'unsafe relative path: ' + repr(value))
    return p

def contains(path, root):
    return path == root or root in path.parents

def regular_tree(path):
    """Same tree hash as minis-compile.py, with exhaustive file-level bindings."""
    path = Path(path)
    need(not path.is_symlink(), 'symlink resource unsupported: ' + str(path))
    need(path.exists(), 'missing resource: ' + str(path))
    if path.is_file():
        return sha(path.read_bytes()), [{'path': '', 'sha256': sha(path.read_bytes()), 'size': path.stat().st_size}]
    need(path.is_dir(), 'not regular file/directory: ' + str(path))
    files = []
    for directory, dirs, names in os.walk(path, followlinks=False):
        dirs[:] = sorted(x for x in dirs if x != '.git')
        for name in dirs + sorted(names):
            q = Path(directory) / name
            need(not q.is_symlink(), 'symlink in resource: ' + str(q))
            if q.is_dir():
                continue
            need(q.is_file(), 'not regular resource: ' + str(q))
            files.append({'path': q.relative_to(path).as_posix(), 'sha256': sha(q.read_bytes()), 'size': q.stat().st_size})
    files.sort(key=lambda x: x['path'])
    return sha(canonical([[x['path'], x['sha256']] for x in files])), files

def decode_text(data):
    if data.startswith((b'\xff\xfe', b'\xfe\xff')):
        return data.decode('utf-16')
    return data.decode('utf-8-sig')

class OpenStep:
    """Strict strings-table grammar, not a lossy split on lines or semicolons."""
    def __init__(self, data):
        self.s, self.i = decode_text(data), 0
    def skip(self):
        while self.i < len(self.s):
            if self.s[self.i].isspace():
                self.i += 1
            elif self.s.startswith('//', self.i):
                end = self.s.find('\n', self.i)
                self.i = len(self.s) if end < 0 else end + 1
            elif self.s.startswith('/*', self.i):
                end = self.s.find('*/', self.i + 2)
                need(end >= 0, 'unterminated strings comment')
                self.i = end + 2
            else:
                break
    def take(self, char):
        self.skip()
        need(self.s.startswith(char, self.i), 'strings: expected %r at %d' % (char, self.i))
        self.i += len(char)
    def atom(self):
        self.skip()
        need(self.i < len(self.s), 'strings: missing atom')
        if self.s[self.i] != '"':
            m = re.match(r'[A-Za-z0-9_.$/+-]+', self.s[self.i:])
            need(m, 'strings: invalid unquoted atom at %d' % self.i)
            self.i += len(m[0])
            return m[0]
        self.i += 1
        result = []
        escapes = {'n': '\n', 'r': '\r', 't': '\t', 'b': '\b', 'f': '\f', 'v': '\v', 'a': '\a', '"': '"', '\\': '\\'}
        while self.i < len(self.s):
            c = self.s[self.i]; self.i += 1
            if c == '"':
                raw = ''.join(result)
                try:
                    return raw.encode('utf-16-le', 'surrogatepass').decode('utf-16-le')
                except UnicodeError as exc:
                    raise ResourceError('strings: unpaired surrogate') from exc
            if c != '\\':
                need(ord(c) >= 32, 'strings: unescaped control character')
                result.append(c); continue
            need(self.i < len(self.s), 'strings: dangling escape')
            c = self.s[self.i]; self.i += 1
            if c in escapes:
                result.append(escapes[c])
            elif c == 'U':
                v = self.s[self.i:self.i + 4]
                need(re.fullmatch('[0-9a-fA-F]{4}', v), 'strings: invalid Unicode escape')
                result.append(chr(int(v, 16))); self.i += 4
            elif c in '01234567':
                m = re.match('[0-7]{0,2}', self.s[self.i:])[0]
                result.append(chr(int(c + m, 8))); self.i += len(m)
            else:
                raise ResourceError('strings: unsupported escape \\' + c)
        raise ResourceError('strings: unterminated quoted string')
    def parse(self):
        self.skip(); braced = self.s.startswith('{', self.i)
        if braced:
            self.i += 1
        result = UniqueDict()
        while True:
            self.skip()
            if self.i == len(self.s) or (braced and self.s[self.i] == '}'):
                break
            key = self.atom(); self.take('='); value = self.atom(); self.take(';')
            result[key] = value
        if braced:
            self.take('}')
        self.skip(); need(self.i == len(self.s), 'strings: trailing tokens')
        return result

def quote(value):
    text(value, 'strings value')
    escaped = []
    for c in value:
        escaped.append({'"': '\\"', '\\': '\\\\', '\n': '\\n', '\r': '\\r', '\t': '\\t'}.get(c, '\\U%04X' % ord(c) if ord(c) < 32 or ord(c) == 127 else c))
    return '"' + ''.join(escaped) + '"'

def strings_bytes(mapping):
    need(all(isinstance(k, str) and isinstance(v, str) for k, v in mapping.items()), '.strings requires string/string dictionary')
    result = ''.join(quote(k) + ' = ' + quote(mapping[k]) + ';\n' for k in sorted(mapping))
    return b'\xff\xfe' + result.encode('utf-16-le')

def plist_read(data):
    if not data.startswith(b'bplist00'):
        need(b'<!ENTITY' not in data and b'<![CDATA[' not in data, 'unsupported XML entity/CDATA')
        # plistlib rejects unknown XML elements; UniqueDict catches duplicates.
    return plistlib.loads(data, dict_type=UniqueDict)

def convert_plist(data, kind, fmt='binary'):
    need(kind in ('strings', 'stringsdict'), 'unknown localized plist kind')
    is_plist = data.startswith(b'bplist00') or decode_text(data).lstrip().startswith(('<',))
    obj = plist_read(data) if is_plist else OpenStep(data).parse()
    need(isinstance(obj, dict), 'localized plist root must be dictionary')
    if kind == 'strings':
        need(all(isinstance(k, str) and isinstance(v, str) for k, v in obj.items()), '.strings must contain string/string pairs')
    else:
        need(all(isinstance(k, str) and isinstance(v, dict) for k, v in obj.items()), '.stringsdict must contain string/dictionary pairs')
    if fmt == 'openstep':
        need(kind == 'strings', 'OpenStep output is only supported for .strings tables')
        output = strings_bytes(obj)
        need(OpenStep(output).parse() == obj, 'strings round-trip mismatch')
    else:
        need(fmt in ('binary', 'xml'), 'unknown plist output format')
        output = plistlib.dumps(obj, fmt=plistlib.FMT_BINARY if fmt == 'binary' else plistlib.FMT_XML, sort_keys=True)
        need(plist_read(output) == obj, 'plist round-trip mismatch')
    return output

def unit(node, where):
    keys(node, {'stringUnit'}, where, {'stringUnit'})
    u = node['stringUnit']; keys(u, {'state', 'value'}, where + '.stringUnit', {'value'})
    if 'state' in u:
        text(u['state'], where + '.state')
    return text(u['value'], where + '.value')

def plural_forms(node, where):
    keys(node, {'plural'}, where, {'plural'})
    forms = node['plural']
    keys(forms, PLURALS, where + '.plural', {'other'})
    return {k: unit(v, where + '.' + k) for k, v in sorted(forms.items())}

def tokens(value, strict=False):
    """Printf scanner skips %% before interpreting any reference or %arg."""
    result = []; i = 0
    while i < len(value):
        if value[i] != '%':
            i += 1; continue
        if value.startswith('%%', i):
            i += 2; continue
        r = REF.match(value, i)
        p = PRINTF.match(value, i)
        if r:
            result.append(('ref', r, i, r.end())); i = r.end()
        elif value.startswith('%arg', i):
            result.append(('arg', None, i, i + 4)); i += 4
        elif p:
            result.append(('printf', p, i, p.end())); i = p.end()
        else:
            need(not strict, 'unsupported percent syntax in plural format at ' + repr(value[i:i + 20]))
            i += 1
    return result

def rule(forms, fmt):
    need(NUMERIC.fullmatch(fmt), 'unsupported plural numeric type: ' + repr(fmt))
    return {'NSStringFormatSpecTypeKey': 'NSStringPluralRuleType', 'NSStringFormatValueTypeKey': fmt, **forms}

def localized(node, source_key, where):
    keys(node, {'stringUnit', 'variations', 'substitutions'}, where)
    if 'substitutions' in node:
        need(set(node) == {'stringUnit', 'substitutions'}, where + ': nested substitutions/variations unsupported')
        host = unit({'stringUnit': node['stringUnit']}, where)
        subs = node['substitutions']; need(isinstance(subs, dict) and subs, where + ': empty substitutions')
        refs = [t for t in tokens(host, True) if t[0] == 'ref']
        need({t[1][2] for t in refs} == set(subs), where + ': missing/unused substitution')
        need(all(t[0] != 'arg' for t in tokens(host, True)), where + ': %arg outside substitution')
        out = {}; positions = set()
        for name, sub in sorted(subs.items()):
            need(re.fullmatch('[A-Za-z_][A-Za-z_0-9]*', name) and name != 'NSStringLocalizedFormatKey', where + ': invalid substitution name')
            keys(sub, {'argNum', 'formatSpecifier', 'variations'}, where + '.' + name, {'argNum', 'formatSpecifier', 'variations'})
            n, fmt = sub['argNum'], sub['formatSpecifier']
            need(type(n) is int and n > 0 and n not in positions, where + ': invalid/duplicate argNum')
            positions.add(n); need(isinstance(fmt, str) and NUMERIC.fullmatch(fmt), where + ': unsupported formatSpecifier')
            for _, ref, _, _ in refs:
                if ref[2] == name and ref[1]:
                    need(int(ref[1]) == n, where + ': reference/argNum mismatch')
            forms = plural_forms(sub['variations'], where + '.' + name)
            for category, value in forms.items():
                ts = tokens(value, True)
                need(all(t[0] in ('arg', 'printf') for t in ts), where + ': nested substitution reference unsupported')
                for kind, match, _, _ in ts:
                    if kind == 'printf':
                        need(not match[1] and not match[2] and not match[3] and match[4] is None and (match[5] or '') + match[6] == fmt,
                             where + ': substitution branch has ambiguous/foreign printf argument')
                need(len(ts) <= 1, where + ': repeated/multiple branch arguments require native compiler')
                for kind, _, start, end in reversed(ts):
                    if kind == 'arg':
                        value = value[:start] + '%' + fmt + value[end:]
                forms[category] = value
            out[name] = rule(forms, fmt)
        # All host arguments must be explicit when mixing ordinary placeholders.
        for kind, match, _, _ in tokens(host, True):
            if kind == 'printf':
                need(match[1], where + ': mixed implicit printf/substitution positions unsupported')
                need(int(match[1]) not in positions, where + ': host printf reuses plural argument')
        for _, ref, start, end in reversed(refs):
            host = host[:start] + '%' + str(subs[ref[2]]['argNum']) + '$#@' + ref[2] + '@' + host[end:]
        return None, {'NSStringLocalizedFormatKey': host, **out}
    if 'variations' in node:
        need(set(node) == {'variations'}, where + ': mixed stringUnit/variations unsupported')
        forms = plural_forms(node['variations'], where)
        candidates = []
        for value in [source_key] + list(forms.values()):
            ts = tokens(value, True)
            need(all(t[0] == 'printf' for t in ts) and len(ts) <= 1,
                 where + ': top-level plural needs at most one unambiguous numeric argument')
            for _, match, _, _ in ts:
                fmt = (match[5] or '') + match[6]
                need(NUMERIC.fullmatch(fmt) and match[1] in (None, '1'), where + ': ambiguous plural selector')
                candidates.append(fmt)
        need(candidates and len(set(candidates)) == 1, where + ': cannot infer unique plural numeric type')
        return None, {'NSStringLocalizedFormatKey': '%#@value@', 'value': rule(forms, candidates[0])}
    value = unit(node, where)
    need(not any(t[0] in ('ref', 'arg') for t in tokens(value)), where + ': unresolved catalog reference')
    return value, None

def compile_catalog(data, stem='Localizable'):
    """Return destination->bytes and full coverage; block entire unknown structures."""
    need(re.fullmatch('[A-Za-z0-9_. -]+', stem) and stem not in ('.', '..'), 'invalid table name')
    d = json_read(data)
    keys(d, {'sourceLanguage', 'strings', 'version'}, 'catalog', {'sourceLanguage', 'strings', 'version'})
    need(d['version'] == '1.0', 'unsupported xcstrings version: ' + repr(d['version']))
    source = text(d['sourceLanguage'], 'sourceLanguage')
    need(isinstance(d['strings'], dict), 'strings must be dictionary')
    locales = {source}
    for k, entry in d['strings'].items():
        text(k, 'catalog key')
        keys(entry, {'comment', 'extractionState', 'localizations', 'shouldTranslate'}, 'entry ' + repr(k))
        for meta in ('comment', 'extractionState'):
            if meta in entry:
                text(entry[meta], meta)
        if 'shouldTranslate' in entry:
            need(type(entry['shouldTranslate']) is bool, 'shouldTranslate must be boolean')
        locs = entry.get('localizations', {})
        need(isinstance(locs, dict), 'localizations must be dictionary')
        locales.update(locs)
    for locale in locales:
        need(re.fullmatch('[A-Za-z0-9]+(?:[-_][A-Za-z0-9]+)*', locale), 'unsafe locale: ' + repr(locale))
    outputs = {}; coverage = {}
    for locale in sorted(locales):
        strings, plurals, explicit, fallback = {}, {}, 0, 0
        for k, entry in sorted(d['strings'].items()):
            locs = entry.get('localizations', {})
            if locale in locs:
                node = locs[locale]; explicit += 1
            else:
                node = locs.get(source, {'stringUnit': {'value': k}}); fallback += 1
            plain, plural = localized(node, k, locale + ':' + repr(k))
            if plural is None:
                strings[k] = plain
            else:
                plurals[k] = plural
        prefix = locale + '.lproj/' + stem
        outputs[prefix + '.strings'] = strings_bytes(strings)
        need(OpenStep(outputs[prefix + '.strings']).parse() == strings, 'catalog strings round-trip mismatch')
        if plurals:
            b = plistlib.dumps(plurals, fmt=plistlib.FMT_XML, sort_keys=True)
            need(plist_read(b) == plurals, 'catalog stringsdict round-trip mismatch')
            outputs[prefix + '.stringsdict'] = b
        need(len(strings) + len(plurals) == len(d['strings']), 'catalog entry loss')
        coverage[locale] = {'entries': len(strings) + len(plurals), 'strings': len(strings), 'plurals': len(plurals),
                            'explicit': explicit, 'sourceFallback': fallback,
                            'keySetSha256': sha(canonical(sorted(d['strings'])))}
    return outputs, {'sourceLanguage': source, 'entries': len(d['strings']), 'locales': coverage,
                     'policy': 'Keep every key including stale/shouldTranslate=false; explicit -> source localization -> key; no locale normalization.'}

def load_driver(root):
    path = root / 'tools/minis-compile.py'
    spec = importlib.util.spec_from_file_location('minis_resource_driver', path)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m

def source_path(root, value):
    p = Path(os.path.abspath(value if Path(value).is_absolute() else root / value))
    need(contains(p, root), 'resource escapes source root: ' + str(p))
    for q in [p] + list(p.parents):
        need(not q.is_symlink(), 'symlink source path: ' + str(q))
        if q == root:
            break
    return p

def runtime_kind(path):
    s = path.suffix.lower()
    if s in ('.png', '.jpg', '.jpeg', '.webp', '.svg', '.pdf'):
        return 'runtime-image'
    if s in ('.ttf', '.otf', '.woff', '.woff2'):
        return 'runtime-font'
    if s in ('.onnx', '.ort', '.tflite', '.mlmodel'):
        return 'runtime-model'
    return 'raw-resource'

def evaluated_contexts(root, target='Minis', reviewed_empty_provider=False):
    """Evaluate the driver's resource settings without a compiler or SDK directory.

    iphoneos is the logical SDKROOT token, not a fabricated SDK path. Only the
    resource_context projection is retained; provider values never leave memory.
    """
    root = Path(root).resolve()
    driver = load_driver(root); project = driver.load_project(root)
    targets = project.inventory(target, 'Release')
    need(not project.issues, 'project inventory needs review: ' + repr(project.issues))
    original = driver.xcconfig
    inputs = {}
    missing_provider = root / 'src/ios/Configs/ProviderCustomization.xcconfig'
    def tracked(path, seen=None):
        path = Path(path).resolve()
        need(contains(path, root), 'configuration outside source root')
        rel = path.relative_to(root).as_posix()
        if path == missing_provider and not path.exists() and reviewed_empty_provider:
            inputs[rel] = {'missing': True, 'reviewedEmpty': True}
            return {}
        inputs[rel] = {'sha256': regular_tree(path)[0]}
        return original(path, seen)
    driver.xcconfig = tracked
    contexts = {}
    for t in targets:
        settings = driver.evaluated_settings(project, t, 'Release', 'iphoneos')
        contexts[t['name']] = driver.resource_context(t, settings)
    return contexts, inputs

def make_recipe(root, target='Minis', contexts=None, reviewed_empty_provider=False):
    root = Path(root).resolve()
    evaluated, context_inputs = evaluated_contexts(root, target, reviewed_empty_provider)
    if contexts is not None:
        need(isinstance(contexts, dict) and contexts == evaluated,
             'supplied contexts differ from driver evaluated resource_context')
    contexts = evaluated
    driver = load_driver(root); project = driver.load_project(root)
    targets = project.inventory(target, 'Release')
    need(not project.issues, 'project inventory needs review: ' + repr(project.issues))
    need(not set(contexts) - {t['name'] for t in targets}, 'context for unknown target')
    recipe = {'schema': SCHEMA + '.recipe', 'configuration': 'Release', 'platform': 'iphoneos', 'architecture': 'arm64',
              'contextEvaluation': {'reviewedEmptyProvider': reviewed_empty_provider, 'inputs': context_inputs},
              'rootTarget': target, 'projectSha256': regular_tree(project.path)[0], 'tools': {}, 'targets': [],
              'policy': {'strings': 'UTF-16LE BOM OpenStep', 'stringsdict': 'XML plist', 'plistConversion': 'binary plist',
                         'fallback': 'explicit -> source localization -> key', 'allEntries': True,
                         'rawAssetsAreSourceRuntimeResources': True, 'nativeCompilerSubstitution': False}}
    for path in [Path(__file__).resolve(), root / 'tools/minis-compile.py', root / 'tools/apelin-preflight.py']:
        recipe['tools'][path.relative_to(root).as_posix()] = regular_tree(path)[0]
    converted = {}
    covered = set()
    for t in targets:
        name = t['name']; context = contexts.get(name)
        if context is not None:
            keys(context, {'target', 'configuration', 'platform', 'settings'}, 'context ' + name,
                 {'target', 'configuration', 'platform', 'settings'})
            need(context['target'] == name and context['configuration'] == 'Release' and context['platform'] == 'iphoneos', 'context target/platform mismatch')
            need(isinstance(context['settings'], dict) and 'PRODUCT_MODULE_NAME' in context['settings'], 'context must include evaluated PRODUCT_MODULE_NAME')
            need(driver.resource_context(t, context['settings']) == context, 'context contains non-resource settings')
            need(not re.search(r'\$[({]', json.dumps(context)), 'context must be fully evaluated')
        tr = {'target': name, 'productType': t['productType'], 'context': context,
              'contextSha256': sha(canonical(context)) if context is not None else None,
              'resources': [], 'compiledInputs': {}, 'blockers': []}
        destinations = set()
        for entry in t['resources']:
            for value in entry['paths']:
                p = source_path(root, value); rel = p.relative_to(root).as_posix(); covered.add(rel)
                item = {'source': rel, 'kind': p.suffix or 'folder', 'status': 'ready', 'mode': 'copy', 'outputs': []}
                tr['resources'].append(item)
                try:
                    need(not entry.get('settings'), 'per-resource build settings require review')
                    h, files = regular_tree(p); item.update(sha256=h, files=files)
                    if p.suffix in COMPILED:
                        tr['compiledInputs'][rel] = h
                    if p.suffix in ('.xcassets', '.storyboard', '.xib'):
                        if p.suffix == '.xcassets':
                            item['assetCatalogs'] = [x['path'] for x in files if x['path'].endswith('Contents.json')]
                        else:
                            xml = ET.fromstring(p.read_bytes())
                            item['interface'] = {'initialViewController': xml.get('initialViewController'),
                                'customClasses': sorted({x.get('customClass') for x in xml.iter() if x.get('customClass')}),
                                'connections': sum(x.tag in ('outlet', 'action', 'segue') for x in xml.iter())}
                        raise ResourceError('real actool required (Assets.car + app-icon partial Info.plist + symbol handling)' if p.suffix == '.xcassets' else 'real ibtool-equivalent required; source XML is not compiled interface')
                    if p.suffix == '.xcstrings':
                        item['mode'] = 'xcstrings'
                        if rel not in converted:
                            converted[rel] = compile_catalog(p.read_bytes(), p.stem)
                        blobs, stats = converted[rel]; item['coverage'] = stats
                        item['outputs'] = [{'destination': dest, 'sha256': sha(b), 'size': len(b)} for dest, b in sorted(blobs.items())]
                    elif p.suffix in ('.strings', '.stringsdict'):
                        item['mode'] = 'plist'
                        b = convert_plist(p.read_bytes(), p.suffix[1:], 'binary')
                        dest = (p.parent.name + '/' if p.parent.suffix == '.lproj' else '') + p.name
                        item['outputs'] = [{'destination': dest, 'sha256': sha(b), 'size': len(b)}]
                    else:
                        dest = (p.parent.name + '/' if p.parent.suffix == '.lproj' else '') + p.name
                        item['outputs'] = [{'destination': dest, 'sha256': h, 'directory': p.is_dir()}]
                        item['runtimeKinds'] = sorted({runtime_kind(Path(x['path'] or p.name)) for x in files})
                    for out in item['outputs']:
                        dest = out['destination']; safe_relative(dest)
                        need(not any(dest == d or dest.startswith(d + '/') or d.startswith(dest + '/') for d in destinations),
                             'colliding resource destination: ' + dest)
                        need(not any(x in ('Frameworks', 'PlugIns', '_CodeSignature') for x in Path(dest).parts)
                             and Path(dest).name not in ('Info.plist', name), 'resource replaces code/identity: ' + dest)
                        destinations.add(dest)
                except (ValueError, OSError, ET.ParseError, plistlib.InvalidFileException) as exc:
                    item.update(status='blocked', reason=str(exc), outputs=[])
                    tr['blockers'].append({'source': rel, 'reason': str(exc)})
        if tr['compiledInputs'] and context is None:
            tr['blockers'].append({'source': None, 'reason': 'evaluated resource_context required from main cache producer; raw PBX settings are not substituted'})
        recipe['targets'].append(tr)
    # Also inventory unbound runtime assets/artwork without turning them into bundle resources.
    extras = []
    for base in (root / 'assets', root / 'src/ios'):
        for directory, dirs, names in os.walk(base, followlinks=False):
            dirs[:] = sorted(d for d in dirs if not (Path(directory) / d).is_symlink() and d not in ('.git', 'Packages', '.build'))
            for n in sorted(names):
                p = Path(directory) / n
                if runtime_kind(p) == 'raw-resource':
                    continue
                rel = p.relative_to(root).as_posix()
                if not any(rel == c or rel.startswith(c + '/') for c in covered):
                    h, _ = regular_tree(p)
                    extras.append({'source': rel, 'sha256': h, 'classification': runtime_kind(p), 'targetMembership': 'none; do not auto-add'})
    recipe['unboundRuntimeAssets'] = sorted(extras, key=lambda x: x['source'])
    return recipe

def recipe_bytes(recipe):
    return canonical(recipe) + b'\n'

def new_output(root, output):
    root, output = Path(root).resolve(), Path(output).absolute()
    need(not output.exists() and not output.is_symlink(), 'output already exists: ' + str(output))
    resolved = output.resolve()
    need(not contains(resolved, root) and not contains(root, resolved), 'output must be outside source and cannot contain source')
    for p in [output] + list(output.parents):
        need(not p.is_symlink(), 'symlink output path: ' + str(p))
    return output

def prepare(root, recipe, pin, output):
    root = Path(root).resolve(); output = new_output(root, output)
    need(re.fullmatch('[0-9a-f]{64}', pin or '') and sha(recipe_bytes(recipe)) == pin, 'reviewed recipe SHA256 mismatch')
    contexts = {t['target']: t['context'] for t in recipe['targets'] if t['context'] is not None}
    current = make_recipe(root, recipe['rootTarget'], contexts, recipe['contextEvaluation']['reviewedEmptyProvider'])
    need(canonical(current) == canonical(recipe), 'source/tool/context/inventory changed after recipe review')
    output.parent.mkdir(parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix='.' + output.name + '-', dir=output.parent))
    try:
        records, parts, all_outputs = [], [], []
        report = {'schema': SCHEMA + '.outputs', 'recipeSha256': pin, 'appBuildPerformed': False,
                  'sourceTreeReadOnly': True, 'targets': [], 'compiledResources': records, 'preparedParts': parts,
                  'outputs': all_outputs, 'limitations': ['No app compilation/link/sign/install performed.',
                    'Localization bytes/plist structure tested locally; Foundation runtime/device lookup not claimed.',
                    'Blocked native assets/interfaces are not renamed, omitted, or faked.']}
        memo = {}
        for tr in recipe['targets']:
            name = tr['target']; safe_relative(name)
            compiled_outputs, raw_outputs = [], []
            for item in tr['resources']:
                if item['status'] != 'ready':
                    continue
                source = source_path(root, item['source'])
                if item['mode'] == 'xcstrings':
                    if item['source'] not in memo:
                        memo[item['source']] = compile_catalog(source.read_bytes(), source.stem)[0]
                    blobs = memo[item['source']]
                elif item['mode'] == 'plist':
                    blobs = {item['outputs'][0]['destination']: convert_plist(source.read_bytes(), source.suffix[1:], 'binary')}
                else:
                    blobs = None
                for out in item['outputs']:
                    dest = out['destination']; rel = 'artifacts/' + name + '/' + dest
                    path = stage / safe_relative(rel); path.parent.mkdir(parents=True, exist_ok=True)
                    if blobs is None:
                        if source.is_dir():
                            # Copy reviewed regular bytes only, without host filesystem
                            # metadata/xattrs (copytree's copy2 is not portable here).
                            path.mkdir()
                            for f in item['files']:
                                child = path / safe_relative(f['path'])
                                child.parent.mkdir(parents=True, exist_ok=True)
                                shutil.copyfile(source / f['path'], child)
                        else:
                            shutil.copyfile(source, path)
                    else:
                        path.write_bytes(blobs[dest])
                    h, fs = regular_tree(path)
                    need(h == out['sha256'], 'non-deterministic output: ' + dest)
                    entry = {'path': rel, 'destination': dest, 'sha256': h}
                    (raw_outputs if item['mode'] == 'copy' else compiled_outputs).append(entry)
                    all_outputs.append({**entry, 'target': name, 'source': item['source'], 'files': fs})
            producer = {'id': 'minis-resources-python-v1', 'recipeSha256': pin, 'tools': recipe['tools'],
                        'algorithms': recipe['policy']}
            if compiled_outputs:
                part = {'target': name, 'inputs': tr['compiledInputs'], 'contextSha256': tr['contextSha256'],
                        'producer': producer, 'outputs': compiled_outputs, 'generatedSwiftSources': [], 'partialInfoPlists': []}
                if not tr['blockers']:
                    records.append(part)
                else:
                    # This is explicitly NOT a compiledResources record; merge native outputs first.
                    parts.append({'target': name, 'preparedInputs': {i['source']: i['sha256'] for i in tr['resources'] if i['status'] == 'ready' and i['mode'] != 'copy'},
                                  'requiredAllInputs': tr['compiledInputs'], 'contextSha256': tr['contextSha256'],
                                  'producer': producer, 'outputs': compiled_outputs, 'blockers': tr['blockers']})
            report['targets'].append({'target': name, 'status': 'blocked' if tr['blockers'] else 'ready',
                                      'blockers': tr['blockers'], 'rawOutputs': raw_outputs,
                                      'compiledOutputCount': len(compiled_outputs)})
        report['status'] = 'blocked' if any(t['blockers'] for t in recipe['targets']) else 'ready'
        report['completeResources'] = report['status'] == 'ready'
        # Reinventory detects deletions, new synchronized files, drift, and formerly-missing inputs appearing.
        need(canonical(make_recipe(root, recipe['rootTarget'], contexts, recipe['contextEvaluation']['reviewedEmptyProvider'])) == canonical(recipe), 'source changed during preparation')
        for out in all_outputs:
            need(regular_tree(stage / out['path'])[0] == out['sha256'], 'output changed during preparation')
        (stage / 'reviewed-recipe.json').write_bytes(recipe_bytes(recipe))
        (stage / 'output-manifest.json').write_bytes(recipe_bytes(report))
        # Fragment is not a complete cache manifest and includes ONLY complete targets.
        if records:
            (stage / 'cache-fragment.json').write_bytes(recipe_bytes({'schema': SCHEMA + '.fragment',
                'recipeSha256': pin, 'appBuildPerformed': False, 'compiledResources': records}))
        os.rename(stage, output)
        return report
    except BaseException:
        shutil.rmtree(stage, ignore_errors=True)
        raise

def expected_metadata(recipe, pin):
    """Derive every non-file report field from the reviewed recipe, fail closed."""
    records, parts, targets = [], [], []
    producer = {'id': 'minis-resources-python-v1', 'recipeSha256': pin, 'tools': recipe['tools'],
                'algorithms': recipe['policy']}
    for t in recipe['targets']:
        compiled, raw = [], []
        for item in t['resources']:
            if item['status'] != 'ready':
                continue
            for o in item['outputs']:
                entry = {'path': 'artifacts/' + t['target'] + '/' + o['destination'],
                         'destination': o['destination'], 'sha256': o['sha256']}
                (raw if item['mode'] == 'copy' else compiled).append(entry)
        if compiled:
            if t['blockers']:
                parts.append({'target': t['target'], 'preparedInputs': {i['source']: i['sha256'] for i in t['resources'] if i['status'] == 'ready' and i['mode'] != 'copy'},
                              'requiredAllInputs': t['compiledInputs'], 'contextSha256': t['contextSha256'],
                              'producer': producer, 'outputs': compiled, 'blockers': t['blockers']})
            else:
                records.append({'target': t['target'], 'inputs': t['compiledInputs'], 'contextSha256': t['contextSha256'],
                                'producer': producer, 'outputs': compiled, 'generatedSwiftSources': [], 'partialInfoPlists': []})
        targets.append({'target': t['target'], 'status': 'blocked' if t['blockers'] else 'ready',
                        'blockers': t['blockers'], 'rawOutputs': raw, 'compiledOutputCount': len(compiled)})
    blocked = any(t['blockers'] for t in recipe['targets'])
    return {'schema': SCHEMA + '.outputs', 'recipeSha256': pin, 'appBuildPerformed': False,
            'sourceTreeReadOnly': True, 'targets': targets, 'compiledResources': records, 'preparedParts': parts,
            'limitations': ['No app compilation/link/sign/install performed.',
                'Localization bytes/plist structure tested locally; Foundation runtime/device lookup not claimed.',
                'Blocked native assets/interfaces are not renamed, omitted, or faked.'],
            'status': 'blocked' if blocked else 'ready', 'completeResources': not blocked}

def verify(root, output, pin):
    root, output = Path(root).resolve(), Path(output).absolute()
    need(not any(p.is_symlink() for p in [output] + list(output.parents)), 'symlink output path')
    need(not contains(output.resolve(), root), 'prepared output cannot be source')
    recipe = json_read((output / 'reviewed-recipe.json').read_bytes())
    need(sha(recipe_bytes(recipe)) == pin, 'reviewed recipe SHA256 mismatch')
    contexts = {t['target']: t['context'] for t in recipe['targets'] if t['context'] is not None}
    need(canonical(make_recipe(root, recipe['rootTarget'], contexts, recipe['contextEvaluation']['reviewedEmptyProvider'])) == canonical(recipe), 'source/recipe drift')
    report = json_read((output / 'output-manifest.json').read_bytes())
    want_metadata = expected_metadata(recipe, pin)
    need(set(report) == set(want_metadata) | {'outputs'}, 'unknown/missing output manifest fields')
    need(canonical({k: v for k, v in report.items() if k != 'outputs'}) == canonical(want_metadata), 'output metadata differs from reviewed recipe')
    need(isinstance(report['outputs'], list), 'outputs must be a list')
    expected = []
    for t in recipe['targets']:
        for item in t['resources']:
            if item['status'] == 'ready':
                for o in item['outputs']:
                    expected.append((t['target'], item['source'], o['destination'], o['sha256']))
    actual = []
    allowed_files = {'reviewed-recipe.json', 'output-manifest.json'}
    for o in report['outputs']:
        keys(o, {'path', 'destination', 'sha256', 'target', 'source', 'files'}, 'output', {'path', 'destination', 'sha256', 'target', 'source', 'files'})
        rel = safe_relative(o['path']); p = output / rel
        need(contains(p.resolve(), output) and str(rel) == 'artifacts/' + o['target'] + '/' + o['destination'], 'output path mismatch')
        h, files = regular_tree(p)
        need(h == o['sha256'] and files == o['files'], 'output hash/content mismatch: ' + str(rel))
        actual.append((o['target'], o['source'], o['destination'], h))
        allowed_files.update((rel / f['path']).as_posix() if f['path'] else rel.as_posix() for f in files)
    need(sorted(actual) == sorted(expected), 'manifest output set mismatch')
    blocked = any(t['blockers'] for t in recipe['targets'])
    need(report['status'] == ('blocked' if blocked else 'ready') and report['completeResources'] is (not blocked), 'manifest falsely reports completeness')
    ready_names = {t['target'] for t in recipe['targets'] if not t['blockers'] and t['compiledInputs']}
    need({r['target'] for r in report['compiledResources']} == ready_names, 'invalid compiledResources target set')
    for r in report['compiledResources']:
        t = next(t for t in recipe['targets'] if t['target'] == r['target'])
        need(r['inputs'] == t['compiledInputs'] and r['contextSha256'] == t['contextSha256'], 'cache fragment input/context mismatch')
        want = [{'path': 'artifacts/' + t['target'] + '/' + o['destination'], 'destination': o['destination'], 'sha256': o['sha256']}
                for i in t['resources'] if i['status'] == 'ready' and i['mode'] != 'copy' for o in i['outputs']]
        need(r['outputs'] == want, 'cache fragment incomplete outputs')
    fragment = output / 'cache-fragment.json'
    if ready_names:
        f = json_read(fragment.read_bytes()); allowed_files.add('cache-fragment.json')
        need(canonical(f) == canonical({'schema': SCHEMA + '.fragment', 'recipeSha256': pin,
            'appBuildPerformed': False, 'compiledResources': report['compiledResources']}), 'cache-fragment mismatch')
    _, all_files = regular_tree(output)
    need({x['path'] for x in all_files} == allowed_files, 'undeclared output files')
    return {'status': report['status'], 'verifiedOutputs': len(actual), 'appBuildPerformed': False,
            'outputManifestSha256': sha((output / 'output-manifest.json').read_bytes())}

def write_new(path, data, root):
    path = new_output(root, path); path.parent.mkdir(parents=True, exist_ok=True)
    try:
        with path.open('xb') as f:
            f.write(data)
    except BaseException:
        if path.exists():
            path.unlink()
        raise

def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    for command in ('inventory', 'recipe', 'prepare', 'verify', 'convert'):
        p = sub.add_parser(command); p.add_argument('--root', type=Path, required=True)
        if command in ('inventory', 'recipe'):
            p.add_argument('--target', default='Minis'); p.add_argument('--contexts', type=Path)
            p.add_argument('--empty-provider-config', type=Path, help='reviewed JSON {}: use empty missing ProviderCustomization in memory only')
            p.add_argument('--output', type=Path, required=command == 'recipe')
        elif command in ('prepare', 'verify'):
            p.add_argument('--output', type=Path, required=True); p.add_argument('--recipe-sha256', required=True)
            if command == 'prepare':
                p.add_argument('--recipe', type=Path, required=True)
        else:
            p.add_argument('--input', type=Path, required=True); p.add_argument('--output', type=Path, required=True)
            p.add_argument('--kind', choices=('strings', 'stringsdict'), required=True)
            p.add_argument('--format', choices=('binary', 'xml', 'openstep'), default='binary')
    args = parser.parse_args(argv)
    try:
        if args.command in ('inventory', 'recipe'):
            contexts = json_read(args.contexts.read_bytes()) if args.contexts else None
            if args.empty_provider_config:
                need(json_read(args.empty_provider_config.read_bytes()) == {}, 'empty provider review input must be exactly a JSON object {}')
            recipe = make_recipe(args.root, args.target, contexts, bool(args.empty_provider_config)); b = recipe_bytes(recipe)
            if args.output:
                write_new(args.output, b, args.root)
            else:
                sys.stdout.buffer.write(b)
            print(json.dumps({'recipeSha256': sha(b), 'targets': [{'target': t['target'], 'resourceCount': len(t['resources']),
                'blockers': len(t['blockers'])} for t in recipe['targets']], 'appBuildPerformed': False}), file=sys.stderr)
            return 0
        if args.command == 'convert':
            need(args.input.resolve() != args.output.resolve(), 'cannot overwrite input')
            b = convert_plist(args.input.read_bytes(), args.kind, args.format)
            write_new(args.output, b, args.root)
            print(json.dumps({'sha256': sha(b), 'bytes': len(b), 'appBuildPerformed': False})); return 0
        if args.command == 'prepare':
            raw = args.recipe.read_bytes()
            need(sha(raw) == args.recipe_sha256, 'recipe file SHA256 mismatch')
            report = prepare(args.root, json_read(raw), args.recipe_sha256, args.output)
            print(json.dumps({'status': report['status'], 'preparedOutputs': len(report['outputs']),
                'cacheReadyTargets': [r['target'] for r in report['compiledResources']], 'appBuildPerformed': False}))
            return 2 if report['status'] == 'blocked' else 0
        print(json.dumps(verify(args.root, args.output, args.recipe_sha256))); return 0
    except (ValueError, OSError, KeyError, TypeError, ET.ParseError, plistlib.InvalidFileException) as exc:
        print(json.dumps({'status': 'error', 'error': str(exc), 'appBuildPerformed': False}), file=sys.stderr)
        return 1

if __name__ == '__main__':
    raise SystemExit(main())
