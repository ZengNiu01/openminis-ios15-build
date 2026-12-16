#!/usr/bin/env python3
"""Fetch exact Agent lock sources; no package resolution or compilation claim."""
import concurrent.futures, hashlib, json, os, pathlib, shutil, subprocess, tarfile, time, urllib.parse
ROOT = pathlib.Path(__file__).resolve().parents[1]
BASE = ROOT / 'deps/agent-swift59'
LOCK = ROOT / 'DevKit/Apelin/Packages/ApelinAgent/Package.resolved'

def sha(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1024*1024), b''): h.update(chunk)
    return h.hexdigest()

def fetch(pin):
    ident, state = pin['identity'], pin['state']
    owner_repo = urllib.parse.urlparse(pin['location']).path.removesuffix('.git').strip('/')
    rev, version = state['revision'], state['version']
    url = f'https://codeload.github.com/{owner_repo}/tar.gz/{rev}'
    archive = BASE / 'archives' / f'{ident}-{rev}.tar.gz'
    short = {'swift-nio': 'nio', 'swift-nio-min': 'nm', 'swift-asn1': 'asn1', 'swift-certificates': 'cert'}
    dest = BASE / short.get(ident, f'upstream/{ident}')
    log = BASE / 'evidence' / f'fetch-{ident}.log'
    for p in (archive.parent, dest.parent, log.parent): p.mkdir(parents=True, exist_ok=True)
    result = {'identity': ident, 'location': pin['location'], 'version': version, 'revision': rev, 'source_url': url, 'kind': pin.get('kind', 'remoteSourceControl')}
    for key in ('reason', 'parent', 'mount_path'):
        if key in pin: result[key] = pin[key]
    if not archive.exists():
        proc = subprocess.run(['curl', '--fail', '--location', '--retry', '2', '--connect-timeout', '20', '--max-time', '360', '--output', str(archive)+'.part', url], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        log.write_bytes(proc.stdout)
        if proc.returncode:
            result.update(status='fetch-failed', exit=proc.returncode)
            print(json.dumps(result), flush=True)
            return result
        pathlib.Path(str(archive)+'.part').rename(archive)
    if not dest.exists():
        # Extract at the final path to avoid temporary path-length overhead
        # in the host filesystem; verify every archive path and byte below.
        stage = dest
        stage.mkdir()
        with tarfile.open(archive, 'r:gz') as tf:
            members = tf.getmembers()
            tops = {m.name.split('/')[0] for m in members}
            if len(tops) != 1: raise ValueError(f'not one source root: {ident}')
            top = next(iter(tops))
            if not top.endswith(rev): raise ValueError(f'archive root mismatch: {top}')
            for m in members:
                rel = pathlib.PurePosixPath(m.name).relative_to(top)
                if not rel.parts: continue
                if '..' in rel.parts or rel.is_absolute(): raise ValueError('unsafe path')
                m.name = str(rel)
                # Reject escaping symlinks/hardlinks; keep normal repository links.
                if m.issym():
                    link = pathlib.PurePosixPath(m.linkname)
                    resolved = (stage / rel.parent / m.linkname).resolve()
                    if link.is_absolute() or not resolved.is_relative_to(stage.resolve()):
                        raise ValueError(f'unsafe symlink: {m.linkname}')
                if m.islnk():
                    m.linkname = str(pathlib.PurePosixPath(m.linkname).relative_to(top))
                tf.extract(m, stage, filter='data')
    with tarfile.open(archive, 'r:gz') as tf:
        if tf.pax_headers.get('comment') != rev:
            raise ValueError(f'Git archive commit comment mismatch: {ident}')
        expected = {}
        expected_links = {}
        for member in tf:
            rel = '/'.join(member.name.split('/')[1:])
            if member.isfile(): expected[rel] = hashlib.sha256(tf.extractfile(member).read()).hexdigest()
            if member.issym(): expected_links[rel] = member.linkname
    for rel, digest in expected.items():
        if not (dest / rel).is_file() or sha(dest / rel) != digest:
            raise ValueError(f'archive/source mismatch: {ident}/{rel}')
    for rel, link in expected_links.items():
        if not (dest / rel).is_symlink() or os.readlink(dest / rel) != link:
            raise ValueError(f'archive/source symlink mismatch: {ident}/{rel}')
    manifests = sorted(dest.glob('Package*.swift'))
    files = sorted(p for p in dest.rglob('*') if p.is_file() and not p.is_symlink())
    inventory = {p.relative_to(dest).as_posix(): sha(p) for p in files}
    if set(inventory) != set(expected): raise ValueError(f'unexpected or missing source files: {ident}')
    symlinks = {p.relative_to(dest).as_posix(): os.readlink(p) for p in dest.rglob('*') if p.is_symlink()}
    inv_path = BASE / 'catalog' / f'{ident}.files.json'
    inv_path.parent.mkdir(exist_ok=True)
    inv_path.write_text(json.dumps(inventory, indent=2, sort_keys=True)+'\n')
    result.update(status='downloaded', archive=archive.relative_to(ROOT).as_posix(), archive_sha256=sha(archive), source=dest.relative_to(ROOT).as_posix(), file_count=len(files), source_bytes=sum(p.stat().st_size for p in files), inventory=inv_path.relative_to(ROOT).as_posix(), inventory_sha256=sha(inv_path), symlinks=symlinks, manifests=[{'path':p.relative_to(dest).as_posix(),'sha256':sha(p),'tools_line':p.read_text().splitlines()[0]} for p in manifests])
    print(f'{ident} {version} files={len(files)} bytes={result["source_bytes"]} sha256={result["archive_sha256"]}', flush=True)
    return result

def main():
    pins = json.loads(LOCK.read_text())['pins']
    supplemental = BASE / 'supplemental-pins.json'
    if supplemental.exists(): pins += json.loads(supplemental.read_text())['pins']
    BASE.mkdir(parents=True, exist_ok=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=5) as pool:
        results = list(pool.map(fetch, pins))
    catalog = {'schema':1,'scope':'ApelinAgent Package.resolved remote pins; source acquisition is not SwiftPM resolution or build','lock_path':str(LOCK.relative_to(ROOT)), 'lock_sha256':sha(LOCK),'swift_compiler_available':bool(shutil.which('swiftc')), 'packages':results}
    path = BASE/'catalog.json'
    path.write_text(json.dumps(catalog,indent=2,sort_keys=True)+'\n')
    print(f'catalog={path} fetched={sum(p["status"]=="downloaded" for p in results)}/{len(pins)}')
    return int(any(p['status']!='downloaded' for p in results))
if __name__ == '__main__': raise SystemExit(main())
