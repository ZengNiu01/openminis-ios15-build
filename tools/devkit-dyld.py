#!/usr/bin/env python3
"""Portable arm64-iOS load-command and packaged-path audit (not AMFI/dyld execution)."""
from pathlib import Path
import argparse
import json
import os
import struct

MAGICS = {b'\xcf\xfa\xed\xfe', b'\xfe\xed\xfa\xcf', b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca', b'\xca\xfe\xba\xbf', b'\xbf\xba\xfe\xca', b'\xce\xfa\xed\xfe', b'\xfe\xed\xfa\xce'}
KNOWN_REQUIRED = {0x80000018, 0x8000001c, 0x8000001f, 0x80000022, 0x80000023, 0x80000028, 0x80000033, 0x80000034}
LOADS = {0xc: False, 0x80000018: True, 0x8000001f: False, 0x80000023: False, 0x20: False}

class DyldError(ValueError):
    pass

def version(text):
    parts = str(text).split('.')
    if not 1 <= len(parts) <= 3 or any(not p.isdecimal() for p in parts):
        raise DyldError('Invalid iOS version: ' + str(text))
    return tuple(int(p) for p in parts) + (0,) * (3 - len(parts))

# Targeted deployment gates, not a complete SDK symbol-availability database.
SYSTEM_LIBRARY_FLOORS = {
    '/System/Library/Frameworks/ActivityKit.framework/ActivityKit': '16.1',
    '/System/Library/Frameworks/AppIntents.framework/AppIntents': '16.0',
    '/System/Library/Frameworks/WeatherKit.framework/WeatherKit': '16.0',
    '/System/Library/Frameworks/Charts.framework/Charts': '16.0',
    '/System/Library/Frameworks/Translation.framework/Translation': '17.4',
    '/System/Library/Frameworks/_Translation_SwiftUI.framework/_Translation_SwiftUI': '17.4',
    '/usr/lib/swift/libswiftSpatial.dylib': '16.0',
}

def packed_version(value):
    return (value >> 16, (value >> 8) & 255, value & 255)

def read_image(path, max_min_os='16.0'):
    data = Path(path).read_bytes()
    if len(data) < 32 or data[:4] != b'\xcf\xfa\xed\xfe':
        raise DyldError('Expected thin little-endian 64-bit Mach-O: ' + str(path))
    _, cpu, subtype, kind, ncmds, size, flags, reserved = struct.unpack_from('<8I', data)
    if cpu != 0x100000c or kind not in (2, 6, 8):
        raise DyldError('Expected arm64 executable/dylib/bundle: ' + str(path))
    if not ncmds or ncmds > size // 8 or size > len(data) - 32:
        raise DyldError('Invalid Mach-O load-command bounds: ' + str(path))
    cursor, end = 32, 32 + size
    loads, rpaths, ids, platforms = [], [], [], []
    for _ in range(ncmds):
        if cursor + 8 > end:
            raise DyldError('Truncated load command: ' + str(path))
        cmd, length = struct.unpack_from('<II', data, cursor)
        if length < 8 or length % 8 or cursor + length > end:
            raise DyldError('Invalid load-command size: ' + str(path))
        def string_at(minimum):
            if length < minimum:
                raise DyldError('Truncated string load command: ' + str(path))
            offset = struct.unpack_from('<I', data, cursor + 8)[0]
            if offset < minimum or offset >= length:
                raise DyldError('Invalid load-command string offset: ' + str(path))
            raw = data[cursor + offset:cursor + length]
            if b'\0' not in raw:
                raise DyldError('Unterminated load-command string: ' + str(path))
            try:
                text = raw.split(b'\0', 1)[0].decode('utf-8')
            except UnicodeDecodeError as exc:
                raise DyldError('Non-UTF8 load-command string: ' + str(path)) from exc
            if not text or any(ord(c) < 32 for c in text):
                raise DyldError('Empty/control-character install path: ' + str(path))
            return text
        if cmd & 0x80000000 and cmd not in KNOWN_REQUIRED:
            raise DyldError('Unsupported required dyld command: ' + hex(cmd))
        if cmd == 0xe:
            if string_at(12) != '/usr/lib/dyld':
                raise DyldError('Unsupported dynamic loader: ' + str(path))
        if cmd in LOADS:
            loads.append({'name': string_at(24), 'weak': LOADS[cmd]})
        elif cmd == 0xd:
            ids.append(string_at(24))
        elif cmd == 0x8000001c:
            rpaths.append(string_at(12))
        elif cmd == 0x32:
            if length < 24:
                raise DyldError('Truncated LC_BUILD_VERSION: ' + str(path))
            platform, minimum, sdk, ntools = struct.unpack_from('<4I', data, cursor + 8)
            if length != 24 + ntools * 8:
                raise DyldError('Invalid LC_BUILD_VERSION tool array: ' + str(path))
            platforms.append((platform, packed_version(minimum)))
        elif cmd in (0x24, 0x25, 0x2f, 0x30):
            if length != 16:
                raise DyldError('Invalid legacy minimum-version command: ' + str(path))
            minimum = packed_version(struct.unpack_from('<I', data, cursor + 8)[0])
            platforms.append((2 if cmd == 0x25 else -1, minimum))
        cursor += length
    if cursor != end:
        raise DyldError('Load-command count/size mismatch: ' + str(path))
    if not platforms or any(p != 2 or v > version(max_min_os) for p, v in platforms):
        raise DyldError('Image platform/minimum OS exceeds supported iOS floor: ' + str(path))
    for dependency in loads:
        floor = SYSTEM_LIBRARY_FLOORS.get(dependency['name'])
        if floor and version(floor) > version(max_min_os) and not dependency['weak']:
            raise DyldError('Strong dependency unavailable on target iOS: ' + dependency['name'] + ' needs ' + floor)
    if kind == 6 and len(ids) != 1:
        raise DyldError('Dylib must declare exactly one LC_ID_DYLIB: ' + str(path))
    if kind != 6 and ids:
        raise DyldError('Non-dylib image declares LC_ID_DYLIB: ' + str(path))
    return {'kind': kind, 'loads': loads, 'rpaths': rpaths, 'installNames': ids,
            'minimumOS': max(v for _, v in platforms)}

def audit_payload(root, install_prefix='', max_min_os='16.0'):
    root = Path(root).resolve(strict=True)
    if not root.is_dir():
        raise DyldError('Payload root must be a directory')
    if install_prefix not in ('', '/var/jb'):
        raise DyldError('Only reviewed rootless/RootHide installation prefixes are accepted')
    images = {}
    for directory, dirs, files in os.walk(root, followlinks=False):
        for name in dirs + files:
            path = Path(directory) / name
            if path.is_symlink():
                raise DyldError('Symlink in packaged payload: ' + str(path))
        for name in files:
            path = Path(directory) / name
            with path.open('rb') as stream:
                magic = stream.read(4)
            if magic in MAGICS:
                images[path] = read_image(path, max_min_os)
    if not images:
        raise DyldError('No Mach-O images in payload')
    records, visited = [], set()
    def inside(path):
        path = Path(os.path.normpath(str(path)))
        if not path.is_relative_to(root):
            raise DyldError('Install path escapes packaged root: ' + str(path))
        return path
    def expand(template, image, executable):
        for token, base in (('@loader_path', image.parent), ('@executable_path', executable)):
            if template == token or template.startswith(token + '/'):
                return inside(str(base) + template[len(token):])
        if template.startswith('/'):
            return inside(root / template.lstrip('/'))
        raise DyldError('Unsupported relative/nested runpath: ' + template)
    def system(name):
        # Record these assumptions explicitly: symbol/OS availability is not
        # established by a filesystem audit. Compatibility dylibs are NOT an
        # assumed OS input (e.g. CompatibilitySpan appeared only in iOS 26).
        if name.startswith('/') and os.path.normpath(name) != name:
            raise DyldError('Noncanonical absolute install path: ' + name)
        return (name.startswith('/usr/lib/') or name.startswith('/System/Library/')) and '/libswiftCompatibility' not in name
    def executable_dir(path):
        for parent in path.parents:
            if parent == root:
                break
            if parent.suffix in ('.app', '.appex'):
                return parent
        return path.parent
    def walk(image, executable, inherited):
        info = images[image]
        key = (image, executable, tuple(inherited))
        if key in visited:
            return
        visited.add(key)
        runpaths = []
        for value in info['rpaths']:
            if install_prefix == '' and (value == '/var/jb' or value.startswith('/var/jb/')):
                raise DyldError('Rootless runpath remains in RootHide payload: ' + str(image))
            p = expand(value, image, executable)
            if p not in runpaths:
                runpaths.append(p)
        for value in inherited:
            if value not in runpaths:
                runpaths.append(value)
        for dependency in info['loads']:
            name = dependency['name']
            record = {'image': image.relative_to(root).as_posix(), 'name': name,
                      'weak': dependency['weak'], 'executableDirectory': executable.relative_to(root).as_posix()}
            if system(name):
                record['resolution'] = 'system-assumption-not-symbol-validation'
                records.append(record)
                continue
            if name.startswith('@rpath/'):
                tail = name[len('@rpath/'):]
                candidates = [inside(p / tail) for p in runpaths]
            else:
                candidates = [expand(name, image, executable)]
            chosen = next((p for p in candidates if p.is_file()), None)
            if chosen is None:
                if dependency['weak']:
                    record['resolution'] = 'optional-weak-absent'
                    records.append(record)
                    continue
                raise DyldError('%s: unresolved strong dependency %s (rpaths=%s)' % (image.relative_to(root), name, info['rpaths']))
            if chosen not in images or images[chosen]['kind'] != 6:
                raise DyldError('Dependency resolves to a non-dylib payload file: ' + str(chosen))
            record['resolution'] = chosen.relative_to(root).as_posix()
            records.append(record)
            walk(chosen, executable, runpaths)
    executables = [p for p, info in images.items() if info['kind'] == 2]
    for image in executables:
        walk(image, image.parent, [])
    # Also validate dynamically loaded/orphan images, without guessing a host
    # executable outside their innermost bundle or installed tool directory.
    checked = {p for p, _, _ in visited}
    for image in images:
        if image not in checked:
            walk(image, executable_dir(image), [])
    return {'schemaVersion': 1, 'checkedImages': len(images), 'entryExecutables': len(executables),
            'installPrefix': install_prefix, 'maximumMinimumOS': max_min_os,
            'packagedPathClosureVerified': True, 'imports': records,
            'systemSymbolAvailabilityVerified': False, 'deviceDyldExecuted': False,
            'codeSignatureOrAMFIVerified': False}

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('root', type=Path); p.add_argument('--prefix', choices=('', '/var/jb'), default='')
    p.add_argument('--minimum-ios', default='16.0'); p.add_argument('--output', type=Path)
    args = p.parse_args()
    try:
        result = audit_payload(args.root, args.prefix, args.minimum_ios)
        code = 0
    except (OSError, DyldError) as exc:
        result = {'packagedPathClosureVerified': False, 'error': str(exc), 'deviceDyldExecuted': False}
        code = 2
    text = json.dumps(result, indent=2) + '\n'
    if args.output:
        args.output.write_text(text)
    print(text, end='')
    return code

if __name__ == '__main__':
    raise SystemExit(main())
