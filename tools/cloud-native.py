#!/usr/bin/env python3
"""Hash-locked native input staging and artifact checks; no package installation."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
LOCK = json.loads((ROOT / 'tools/cloud-native-sources.json').read_text())


def sha(path):
    h = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(chunk)
    return h.hexdigest()


def tree_sha(path):
    h = hashlib.sha256()
    for file in sorted(path.rglob('*')):
        if file.is_file():
            h.update(str(file.relative_to(path)).encode() + b'\0' + bytes.fromhex(sha(file)))
    return h.hexdigest()


def resources(root):
    base = root / 'deps/resources'
    archive = base / 'alpine-rootfs.zip'
    expected = LOCK['resources']
    if not archive.is_file() or sha(archive) != expected['rootfsSha256']:
        raise SystemExit('Missing or changed verified alpine-rootfs.zip; restore the source snapshot resource before building')
    with zipfile.ZipFile(archive) as z:
        bad = z.testzip()
        if bad or 'alpine-rootfs/meta.db' not in z.namelist():
            raise SystemExit('Invalid fakefs rootfs ZIP')
    bundle = base / 'RootfsPatch.bundle'
    if tree_sha(bundle) != expected['rootfsPatchTreeSha256']:
        raise SystemExit('Missing or changed RootfsPatch.bundle')


def fetch(cache):
    cache.mkdir(parents=True, exist_ok=True)
    for row in LOCK['sources']:
        dest = cache / row['archive']
        if dest.exists():
            if sha(dest) != row['sha256']:
                raise SystemExit(f'Hash mismatch in cache: {dest}; remove and retry')
        else:
            temp = dest.with_suffix(dest.suffix + '.part')
            subprocess.run(['curl', '--fail', '--location', '--retry', '3', '--connect-timeout', '30', '--max-time', '300', row['url'], '-o', str(temp)], check=True)
            if sha(temp) != row['sha256']:
                temp.unlink()
                raise SystemExit(f'Upstream hash mismatch: {row["name"]}')
            temp.replace(dest)
        print(f'verified {row["name"]}: {row["sha256"]}', flush=True)


def unpack(archive, dest):
    # GitHub archives include empty submodule directories.
    dest.mkdir(parents=True, exist_ok=True)
    with tarfile.open(archive) as tar:
        # The locked release archives have a single top-level directory.
        members = tar.getmembers()
        top = members[0].name.split('/')[0]
        for m in members:
            parts = Path(m.name).parts
            if not parts or parts[0] != top or '..' in parts or m.name.startswith('/'):
                raise SystemExit(f'Unsafe archive member: {m.name}')
        # Strip the release prefix before extraction, avoiding long intermediate
        # paths on Windows-backed developer checkouts. data_filter also rejects
        # escaping links and special files (Python >=3.12 required).
        selected = []
        for m in members:
            parts = Path(m.name).parts
            if len(parts) == 1:
                continue
            m.name = str(Path(*parts[1:]))
            if m.islnk():
                link = Path(m.linkname).parts
                if not link or link[0] != top:
                    raise SystemExit('Unexpected archive hardlink')
                m.linkname = str(Path(*link[1:]))
            selected.append(m)
        tar.extractall(dest, members=selected, filter='data')


def stage(work, cache):
    if work.exists():
        raise SystemExit(f'Build work already exists: {work}; choose a new CLOUD_NATIVE_BUILD or remove only this generated directory')
    resources(ROOT)
    work.mkdir(parents=True)
    deps = work / 'deps'
    deps.mkdir()
    for name in ('build_lame.sh', 'build_ffmpeg.sh', 'build_ish.sh', 'build_aot.sh', 'build_rclone_ios.sh'):
        shutil.copy2(ROOT / 'deps' / name, deps / name)
    for name in ('ffmpeg-patch', 'rclone-mobile', 'aot'):
        source = ROOT / 'deps' / name
        if not source.is_dir():
            raise SystemExit(f'Required source missing: {source}')
        shutil.copytree(source, deps / name, ignore=shutil.ignore_patterns('.git', '.build', '.build-*', '*.o', '*.a'))
    if not (deps / 'aot/README.md').is_file():
        raise SystemExit('AOT build chain missing deps/aot/README.md')
    for row in LOCK['sources']:
        archive = cache / row['archive']
        if sha(archive) != row['sha256']:
            raise SystemExit(f'Hash mismatch before extraction: {archive}')
        unpack(archive, deps / row['directory'])
    # Archive snapshots lack git metadata. Override only initialization in the
    # generated copy; the exact upstream gitlinks were fetched and hash checked.
    script = deps / 'build_ish.sh'
    text = script.read_text()
    call = '\nmain "$@"'
    if text.count(call) != 1:
        raise SystemExit('build_ish.sh entry changed: review archive initialization adapter')
    text = text.replace(call, '\ninit_submodules() {\n  test -d "$ISH_DIR/deps/libapps" && test -d "$ISH_DIR/deps/libarchive"\n}\nmain "$@"')
    script.write_text(text)
    (deps / 'resources').mkdir()
    shutil.copy2(ROOT / 'deps/resources/alpine-rootfs.zip', deps / 'resources/alpine-rootfs.zip')
    shutil.copytree(ROOT / 'deps/resources/RootfsPatch.bundle', deps / 'resources/RootfsPatch.bundle')
    # Preserve provenance and detect any accidentally omitted recipe inputs.
    evidence = {'sources': LOCK, 'recipes': {name: sha(ROOT / 'deps' / name) for name in ('build_lame.sh', 'build_ffmpeg.sh', 'build_ish.sh', 'build_aot.sh', 'build_rclone_ios.sh')}, 'aotImages': sorted(p.name for p in (deps / 'aot').glob('aot_*.S'))}
    (work / 'native-inputs.json').write_text(json.dumps(evidence, indent=2) + '\n')


def verify(work):
    deps = work / 'deps'
    for name in ('libish.a', 'libish_emu.a', 'libfakefs.a', 'libish_aot.a'):
        path = deps / 'libs' / name
        if not path.is_file() or path.stat().st_size < 8:
            raise SystemExit(f'Missing archive: {path}')
        # Xcode 26.6 misparses -verify_arch on the baseline toolchain.
        result = subprocess.run(['xcrun', 'lipo', '-archs', str(path)], check=True, capture_output=True, text=True)
        archs = result.stdout.split()
        if 'arm64' not in archs:
            raise SystemExit(f'{name} does not contain arm64 (lipo -archs: {archs})')
    vdso = deps / 'resources/libvdso.so.elf'
    data = vdso.read_bytes()
    if len(data) < 64 or data[:4] != b'\x7fELF' or int.from_bytes(data[18:20], 'little') != 183:
        raise SystemExit('VDSO must be a nonempty AArch64 ELF, not a placeholder')
    for relative in ('include/ish/ish.h', 'include/ish/fs/devices.h', 'lame-build/lib/libmp3lame.a'):
        if not (deps / relative).is_file():
            raise SystemExit(f'Missing required native output: {relative}')
    config = (deps / 'ffmpeg-6.1.2/config.h').read_text()
    components = (deps / 'ffmpeg-6.1.2/config_components.h').read_text()
    for flag in ('CONFIG_LIBMP3LAME', 'CONFIG_VIDEOTOOLBOX'):
        if f'#define {flag} 1' not in config:
            raise SystemExit(f'FFmpeg silently dropped required feature: {flag}')
    if '#define CONFIG_YADIF_VIDEOTOOLBOX_FILTER 1' not in components:
        raise SystemExit('FFmpeg silently dropped Metal yadif_videotoolbox')
    for name in ('FFmpeg', 'libavcodec', 'libavformat', 'libavutil', 'libavfilter', 'libswresample', 'libswscale', 'Rclone'):
        if not (deps / f'frameworks/{name}.xcframework/Info.plist').is_file():
            raise SystemExit(f'Missing {name}.xcframework')
    symbols = subprocess.check_output(['xcrun', 'nm', '-gU', str(deps / 'frameworks/FFmpeg.framework/FFmpeg')], text=True)
    if '_ffmpeg_main' not in symbols:
        raise SystemExit('FFmpeg umbrella missing ffmpeg_main')
    resources(work)
    print('Native artifact checks passed on this macOS host; application link/device runtime not tested')


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('action', choices=['plan', 'fetch', 'stage', 'verify', 'resources'])
    p.add_argument('--work', type=Path, default=ROOT / 'build/cloud-native/work')
    p.add_argument('--cache', type=Path, default=ROOT / 'build/cloud-native-downloads')
    args = p.parse_args()
    if args.action == 'plan':
        print(json.dumps(LOCK, indent=2))
    elif args.action == 'fetch':
        fetch(args.cache)
    elif args.action == 'stage':
        stage(args.work, args.cache)
    elif args.action == 'verify':
        verify(args.work)
    else:
        resources(ROOT)
        print('Source snapshot rootfs ZIP and RootfsPatch hash verified')


if __name__ == '__main__':
    main()
