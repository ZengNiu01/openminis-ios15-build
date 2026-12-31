"""Cache inputs and evidence for the macOS coordinator. Run from checkout root."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys

OUT = Path('cloud-output')
WORK = OUT / 'work'
DEPS = WORK / 'source/deps'
PUBLISHED = ('libs', 'include', 'frameworks', 'resources/libvdso.so.elf')
NATIVE_INPUTS = ('tools/cloud-native-sources.json', 'tools/cloud-native.py',
                 'scripts/cloud-native.sh', 'deps/build_lame.sh', 'deps/build_ffmpeg.sh',
                 'deps/build_ish.sh', 'deps/build_aot.sh', 'deps/build_rclone_ios.sh',
                 'deps/rclone-mobile', 'deps/aot', 'deps/ffmpeg-patch',
                 'deps/resources/RootfsPatch.bundle', 'deps/resources/alpine-rootfs.zip')


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b''):
            h.update(chunk)
    return h.hexdigest()


def files(base, names):
    result = {}
    for name in names:
        root = base / name
        if root.is_symlink() or not root.exists():
            raise ValueError('missing or linked root: ' + name)
        for path in ([root] if root.is_file() else sorted(root.rglob('*'))):
            key = str(path.relative_to(base))
            if path.is_symlink():
                if not path.resolve(strict=True).is_relative_to(base.resolve()):
                    raise ValueError('link outside ' + name)
                result[key] = 'link:' + os.readlink(path)
            elif path.is_file():
                result[key] = digest(path)
    return result


def command(*args):
    return subprocess.check_output(args, text=True).strip()


def signature(*values):
    return hashlib.sha256(json.dumps(values, sort_keys=True).encode()).hexdigest()


def platform_key():
    return signature(command('xcodebuild', '-version'), command('xcrun', 'swiftc', '--version'),
                     command('xcrun', '--sdk', 'iphoneos', '--show-sdk-version'),
                     os.uname().machine, os.getenv('CLOUD_MINIMUM_IOS', '15.0'), 'Release-iphoneos-arm64')


def native_key(platform):
    return signature(platform, files(Path('.'), NATIVE_INPUTS),
                     command('go', 'env', 'GOVERSION'), os.getenv('GOTOOLCHAIN', 'go1.25.5'),
                     os.getenv('GOEXPERIMENT', 'nojsonv2'), command('meson', '--version'),
                     command('brew', 'list', '--versions', 'llvm', 'lld', 'libarchive'))


def inventory():
    # Only seal products published after cloud-native.py verify, not partial builds.
    required = ['libs/' + n + '.a' for n in ('libish', 'libish_emu', 'libfakefs', 'libish_aot')]
    required += ['include/ish/ish.h', 'include/ish/fs/devices.h', 'frameworks/FFmpeg.framework/FFmpeg',
                 'frameworks/Rclone.xcframework/Info.plist', 'resources/libvdso.so.elf']
    for item in required:
        p = DEPS / item
        if not p.is_file() or not p.stat().st_size:
            raise ValueError('missing/empty ' + item)
    items = files(DEPS, PUBLISHED)
    items['native-inputs.json'] = digest(OUT / 'evidence/native-inputs.json')
    return items


def native_check(stamp):
    manifest = WORK / 'native-manifest.json'
    if not manifest.is_file():
        return 'no sealed cache'
    try:
        info = json.loads(manifest.read_text())
        if not isinstance(info, dict) or info.get('stamp') != stamp:
            return 'recipe or toolchain changed'
        if info.get('files') != inventory():
            return 'native product set or digest changed'
    except (OSError, ValueError, RuntimeError):
        return 'incomplete products or unreadable cache'
    return 'verified'


def cas_size(directory, limit_mib):
    size = 0
    if directory.is_symlink():
        return False, 'linked root'
    for p in directory.rglob('*'):
        if p.is_symlink():
            return False, 'linked entry'
        if p.is_file():
            size += p.stat().st_size
    if not size:
        return False, 'empty or absent'
    if size > limit_mib * 1024 * 1024:
        return False, f'{size} bytes exceeds {limit_mib} MiB'
    return True, f'{size} bytes within {limit_mib} MiB'


def checkout_state(layer):
    # Compare SwiftPM's own workspace states before/after successful strict resolution.
    base = WORK / (layer + '-packages')
    result = {}
    try:
        data = json.loads((base / 'workspace-state.json').read_text())['object']
        for dep in data['dependencies']:
            revision = dep['state'].get('checkoutState', {}).get('revision')
            directory = base / 'checkouts' / dep['subpath']
            if revision and directory.is_dir():
                result[dep['packageRef']['identity']] = revision
    except (KeyError, TypeError, AttributeError, OSError, ValueError):
        return {}
    return result


def app_stats(log):
    hits = misses = 0
    if log.is_file():
        with log.open(errors='replace') as stream:
            for line in stream:
                match = re.search(r'\bremark: .*?\b(?:compile|compilation|backend|frontend) cache (hit|miss)\b', line, re.I)
                if match:
                    hits += match[1].lower() == 'hit'
                    misses += match[1].lower() == 'miss'
    if not hits and not misses:
        return 'unconfirmed (no explicit compiler hit/miss remarks)'
    return f'compiler remarks: hits={hits}, misses={misses}; not attributed to a prior run'


def engine_stamp():
    root = Path.cwd()
    h = hashlib.sha256()
    # 只对引擎真正吃进去的输入取哈希：Apelin 源码。刻意不包含 cloud-build.sh
    # 本身 —— 改版本号、调 CI 参数都会让它变，那等于每次都白白重编一次引擎。
    # [T-engine-cache-hit] 也不再包含 Packaging/MinisDevKit：那是主应用自己的
    # entitlement / profiles.json，引擎（MinisDevKitEngine）根本不读；1.15.45
    # 就是因为「只改了主应用 entitlements 和版本号」而击穿 stamp，白等 25 分钟
    # 重编引擎。脚本逻辑真变了，靠 ENGINE_MODEL 手动击穿。
    files = []
    for base in (root / 'DevKit/Apelin',):
        files.extend(p for p in base.rglob('*')
                     if p.is_file() and '.build' not in p.parts and 'derivedData' not in p.parts)
    for path in sorted(files):
        h.update(str(path.relative_to(root)).encode())
        h.update(path.read_bytes())
    h.update(subprocess.check_output(['xcrun', 'swiftc', '--version']))
    return h.hexdigest()


def main(action, *args):
    if action == 'keys':
        platform = platform_key()
        print('platform=' + platform)
        print('native=' + native_key(platform))
        print('engine=' + engine_stamp())
    elif action == 'engine':
        print(engine_stamp())
    elif action == 'native':
        print(native_key(platform_key()))
    elif action == 'check':
        print(native_check(args[0]))
    elif action == 'seal':
        data = {'stamp': args[0], 'files': inventory()}
        (WORK / 'native-manifest.json').write_text(json.dumps(data, sort_keys=True))
    elif action == 'cas':
        ok, reason = cas_size(WORK / 'app-derived/CompilationCache.noindex', int(args[0]))
        print('::notice title=App cache save policy::' + ('eligible: ' if ok else 'skip: ') + reason)
        with open(os.environ['GITHUB_OUTPUT'], 'a') as out:
            print('save=' + str(ok).lower(), file=out)
    elif action == 'stats':
        print(app_stats(OUT / 'logs/app-build.log'))
    elif action in ('before', 'after'):
        layer = args[0]
        path = WORK / (layer + '-before.json')
        current = checkout_state(layer)
        if action == 'before':
            path.write_text(json.dumps(current))
        else:
            prior = json.loads(path.read_text())
            count = sum(prior.get(k) == v for k, v in current.items())
            if current:
                print(f'strict resolve OK; matching pre-existing checkout revisions {count}/{len(current)}; new or changed {len(current)-count}')
            else:
                print('strict resolve OK; checkout reuse unconfirmed (no revision evidence)')
    else:
        raise SystemExit('unknown cache operation')


if __name__ == '__main__':
    main(*sys.argv[1:])
