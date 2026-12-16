#!/usr/bin/env python3
"""Thin actual Xcode app/engine products before staging and ldid signing (run #9).

No source replacement, codesigning, installation or downloads. All universal
images must contain arm64; missing products and symlinks fail closed.
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile

FAT_MAGICS = {b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca', b'\xca\xfe\xba\xbf', b'\xbf\xba\xfe\xca'}
THIN_ARM64 = b'\xcf\xfa\xed\xfe'


def run(command):
    result = subprocess.run([str(x) for x in command], capture_output=True, text=True)
    if result.returncode:
        raise ValueError('Command failed: %s\n%s' % (command[0], result.stderr[-3000:]))
    return result.stdout.strip()


def arm64(path):
    with path.open('rb') as stream:
        header = stream.read(32)
    if len(header) != 32 or header[:4] != THIN_ARM64 or struct.unpack_from('<I', header, 4)[0] != 0x100000c:
        raise ValueError('Expected thin little-endian arm64 Mach-O: ' + str(path))


def thin_file(path, lipo='lipo'):
    if path.is_symlink() or not path.is_file():
        raise ValueError('Expected regular product: ' + str(path))
    with path.open('rb') as stream:
        magic = stream.read(4)
    if magic not in FAT_MAGICS:
        return False
    archs = run([lipo, '-archs', path]).split()
    if 'arm64' not in archs:
        raise ValueError('Universal product lacks arm64: ' + str(path))
    # Even a one-slice FAT header must be removed for the packaging auditor.
    fd, temporary = tempfile.mkstemp(prefix='.' + path.name + '.cloudthin-', dir=path.parent)
    os.close(fd)
    temporary = Path(temporary)
    try:
        run([lipo, '-thin', 'arm64', path, '-output', temporary])
        # Xcode also emits universal static framework archives. lipo -thin
        # correctly produces an ar archive for those, not a Mach-O dylib.
        # Retain the exact architecture check for both output formats.
        with temporary.open('rb') as stream:
            is_archive = stream.read(8) == b'!<arch>\n'
        if not is_archive:
            arm64(temporary)
        if run([lipo, '-archs', temporary]).split() != ['arm64']:
            raise ValueError('lipo did not produce exactly arm64: ' + str(path))
        shutil.copystat(path, temporary)
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)
    print('thinned to arm64:', path)
    return True


def thin_products(roots, lipo='lipo'):
    count = 0
    for base in roots:
        root = Path(base)
        if root.is_symlink() or not root.is_dir():
            raise ValueError('Missing regular products directory: ' + str(root))
        for path in sorted(root.rglob('*')):
            if path.is_symlink():
                raise ValueError('Symlink in Xcode products: ' + str(path))
            if path.is_file():
                count += thin_file(path, lipo)
    print('cloud-thin: thinned', count, 'image(s)')
    return count


def prepare_runtime(output, lipo='lipo', swiftc=None):
    output = Path(output)
    if output.is_symlink() or (output.exists() and (not output.is_dir() or any(output.iterdir()))):
        raise ValueError('Swift runtime output must be absent or empty')
    swiftc = Path(swiftc or run(['xcrun', '--sdk', 'iphoneos', '--find', 'swiftc']))
    candidates = sorted((swiftc.parent.parent / 'lib').glob('swift-*/iphoneos/libswiftCompatibilitySpan.dylib'))
    if len(candidates) != 1:
        raise ValueError('Need exactly one toolchain libswiftCompatibilitySpan.dylib; found %d' % len(candidates))
    source = candidates[0]
    if source.is_symlink() or not source.is_file():
        raise ValueError('Expected regular Swift runtime source')
    output.mkdir(parents=True, exist_ok=True)
    dest = output / source.name
    shutil.copy2(source, dest)
    thin_file(dest, lipo)
    arm64(dest)
    if run([lipo, '-archs', dest]).split() != ['arm64']:
        raise ValueError('Swift compatibility runtime is not arm64')
    # lipo preserves the dylib ID; cloud-package audits the original install name
    # /usr/lib/swift/libswiftCompatibilitySpan.dylib before copying/signing it.
    return {'source': str(source), 'prepared': str(dest), 'architectures': ['arm64']}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('products', nargs='*', type=Path)
    parser.add_argument('--prepare-swift-runtime', type=Path)
    parser.add_argument('--swiftc', type=Path, help='Explicit toolchain swiftc path (also enables portable fixtures)')
    parser.add_argument('--lipo', default='lipo')
    args = parser.parse_args()
    if not args.products and not args.prepare_swift_runtime:
        parser.error('supply app/engine product directories or --prepare-swift-runtime')
    try:
        report = {}
        if args.prepare_swift_runtime:
            report['runtime'] = prepare_runtime(args.prepare_swift_runtime, args.lipo, args.swiftc)
        if args.products:
            report['thinned'] = thin_products(args.products, args.lipo)
        print(json.dumps(report, indent=2))
        return 0
    except (OSError, ValueError) as exc:
        print(json.dumps({'ok': False, 'error': str(exc)}))
        return 2


if __name__ == '__main__':
    raise SystemExit(main())
