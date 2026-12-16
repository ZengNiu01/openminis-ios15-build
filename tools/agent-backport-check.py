#!/usr/bin/env python3
"""Offline Agent provenance + manifest audit. NOT a Swift parser/build test."""
import argparse, hashlib, json, os, pathlib, re, shutil, tarfile
ROOT = pathlib.Path(__file__).resolve().parents[1]
BASE = ROOT / 'deps/agent-swift59'
AGENT = ROOT / 'DevKit/Apelin/Packages/ApelinAgent'

def sha(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1024*1024), b''): h.update(chunk)
    return h.hexdigest()

def tools_version(text):
    m = re.search(r'^//\s*swift-tools-version:\s*(\d+)\.(\d+)', text)
    if not m: raise ValueError('missing Swift tools directive')
    return tuple(map(int, m.groups()))

def archive_files(path):
    with tarfile.open(path, 'r:gz') as tf:
        commit = tf.pax_headers.get('comment')
        files = {m.name.split('/', 1)[-1]: hashlib.sha256(tf.extractfile(m).read()).hexdigest() for m in tf if m.isfile()}
    return commit, files

def verify_package(p, root=ROOT):
    archive, source, inv = (root / p[k] for k in ('archive','source','inventory'))
    if sha(archive) != p['archive_sha256']: raise ValueError(f'archive hash changed: {p["identity"]}')
    if sha(inv) != p['inventory_sha256']: raise ValueError(f'inventory changed: {p["identity"]}')
    commit, expected = archive_files(archive)
    if commit != p['revision']: raise ValueError(f'archive commit changed: {p["identity"]}')
    listed = json.loads(inv.read_text())
    if expected != listed: raise ValueError(f'archive inventory mismatch: {p["identity"]}')
    actual = {f.relative_to(source).as_posix(): sha(f) for f in source.rglob('*') if f.is_file() and not f.is_symlink()}
    if actual != expected: raise ValueError(f'extracted source changed: {p["identity"]}')
    links = {f.relative_to(source).as_posix():os.readlink(f) for f in source.rglob('*') if f.is_symlink()}
    if links != p.get('symlinks', {}): raise ValueError(f'extracted symlinks changed: {p["identity"]}')
    return len(expected)

def manifest_record(identity, path):
    text = path.read_text()
    # Literal declaration inventory, not execution of #if/environment branches.
    declarations = []
    for match in re.finditer(r'\.package\(\s*(url|path):\s*"([^"]+)"([^\n]*)', text):
        declarations.append({'kind':match[1], 'location':match[2], 'line':text.count('\n',0,match.start())+1, 'declaration':match[0].strip()})
    version = tools_version(text)
    return {'identity':identity, 'manifest':path.relative_to(ROOT).as_posix(), 'sha256':sha(path), 'tools_version':'.'.join(map(str,version)), 'swift59_manifest_blocked':version>(5,9), 'language_mode6':bool(re.search(r'swiftLanguageModes:\s*\[\.v6\]',text)), 'declarations':declarations}

def audit():
    catalog = json.loads((BASE/'catalog.json').read_text())
    if sha(ROOT/catalog['lock_path']) != catalog['lock_sha256']: raise ValueError('Agent lock changed after acquisition')
    pins = json.loads((AGENT/'Package.resolved').read_text())['pins']
    by_id = {p['identity']:p for p in catalog['packages']}
    for pin in pins:
        p = by_id[pin['identity']]
        if p['revision'] != pin['state']['revision'] or p['version'] != pin['state']['version']: raise ValueError('lock/catalog pin mismatch')
    verified = sum(verify_package(p) for p in catalog['packages'])
    manifests = [manifest_record('ApelinAgent', AGENT/'Package.swift')]
    for p in catalog['packages']:
        for m in p['manifests']:
            manifests.append(manifest_record(p['identity'], ROOT/p['source']/m['path']))
    selected = [p for p in catalog['packages'] if p.get('kind') != 'alternativeEvidence']
    urls = {p['location'].lower().removesuffix('.git') for p in selected}
    uncovered = sorted({d['location'] for m in manifests if m['identity'] != 'swift-nio-min' for d in m['declarations'] if d['kind']=='url' and d['location'].lower().removesuffix('.git') not in urls})
    if uncovered: raise ValueError(f'unacquired manifest declarations: {uncovered}')
    k_commit,k_tag_files=archive_files(BASE/'archives/kwwk-v0.1.139.tar.gz')
    if k_commit != by_id['kwwk']['revision'] or k_tag_files != json.loads((ROOT/by_id['kwwk']['inventory']).read_text()): raise ValueError('kwwk exact tag/commit sources differ')
    n_commit,n_tag_files=archive_files(BASE/'archives/swift-nio-2.98.0-tag.tar.gz')
    if n_commit != by_id['swift-nio-min']['revision'] or n_tag_files != json.loads((ROOT/by_id['swift-nio-min']['inventory']).read_text()): raise ValueError('NIO minimum tag/commit sources differ')
    for p in selected:
        if p.get('kind') == 'gitSubmodule':
            tree = json.loads((BASE/'evidence/upstream'/f'{p["parent"]}-tree.json').read_text())
            parent = by_id[p['parent']]
            if tree['sha'] != parent['revision']: raise ValueError('gitlink parent mismatch')
            if not any(x['path']==p['mount_path'] and x['mode']=='160000' and x['sha']==p['revision'] for x in tree['tree']): raise ValueError('gitlink revision mismatch')
    owned_paths = [AGENT/'Package.swift', AGENT/'Package.resolved']
    owned_paths += [f for sub in ('Sources','Tests') for f in (AGENT/sub).rglob('*') if f.is_file()]
    owned = {f.relative_to(AGENT).as_posix():sha(f) for f in owned_paths}
    snap = BASE/'evidence/ApelinAgent-owned-files.json'
    if snap.exists() and json.loads(snap.read_text()) != owned: raise ValueError('owned Agent sources/manifest/tests changed after audit snapshot')
    if not snap.exists(): snap.write_text(json.dumps(owned,indent=2,sort_keys=True)+'\n')
    test_imports = [f for f in (AGENT/'Tests').rglob('*.swift') if re.search(r'^import Testing$',f.read_text(),re.M)]
    locks_main = json.loads((ROOT/'DevKit/Apelin/Apelin.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved').read_text())['pins']
    main_by = {p['identity']:p['state'] for p in locks_main}
    mismatches = [p['identity'] for p in pins if p['identity'] in main_by and p['state']!=main_by[p['identity']]]
    return {'schema':1,'provenance_verified':True,'objects_verified':len(catalog['packages']),'files_verified':verified,'root_lock_pins':len(pins),'root_lock_schema':json.loads((AGENT/'Package.resolved').read_text())['version'],'root_main_pin_differences':mismatches,'remote_literal_declaration_coverage_complete':not uncovered,'swiftpm_resolve_executed':False,'manifests':manifests,'manifest_blocker_count':sum(m['swift59_manifest_blocked'] for m in manifests),'agent_source_files':len(list((AGENT/'Sources').rglob('*.swift'))),'agent_test_files':len(list((AGENT/'Tests').rglob('*.swift'))),'testing_import_files':len(test_imports),'swiftc_on_path':shutil.which('swiftc'),'source_backport_applied':False,'swift59_compatible_verified':False,'semantic_typecheck_executed':False,'full_minis_build_verified':False,'runtime_verified':False}

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--require-compatible', action='store_true', help='fail closed (78) unless Swift 5.9 compatibility is actually verified')
    args = parser.parse_args()
    result = audit()
    (BASE/'evidence/source-audit.json').write_text(json.dumps(result,indent=2,sort_keys=True)+'\n')
    for key in ('objects_verified','files_verified','root_lock_pins','root_lock_schema','manifest_blocker_count','agent_source_files','agent_test_files','testing_import_files','swiftc_on_path','swift59_compatible_verified','semantic_typecheck_executed','full_minis_build_verified'):
        print(f'{key}={json.dumps(result[key])}')
    print('result=provenance_passed_compatibility_blocked')
    return 78 if args.require_compatible and not result['swift59_compatible_verified'] else 0
if __name__ == '__main__': raise SystemExit(main())
