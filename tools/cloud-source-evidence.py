#!/usr/bin/env python3
"""Record checkout identity and actual build-entry hashes, without reading credentials."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
INPUTS = (
    '.github/workflows/cloud-build.yml', 'scripts/cloud-build.sh', 'scripts/cloud-native.sh',
    'scripts/cloud-prepare.py', 'scripts/cloud-thin.py', 'scripts/cloud-package.py',
    'tools/build-identity.py', 'tools/cloud-native.py', 'tools/cloud-native-sources.json',
    'src/ios/Minis.xcodeproj/project.pbxproj', 'src/ios/Info.plist',
    'DevKit/Apelin/Apelin.xcodeproj/project.pbxproj', 'Packaging/MinisDevKit/profiles.json',
    'Packaging/MinisDevKit/Minis.entitlements', 'Packaging/MinisDevKit/Daemon.entitlements',
    'SOURCE-MANIFEST.json',
)


def git_hash(root, ref):
    command = subprocess.run(['git', '-C', str(root), 'rev-parse', ref], capture_output=True, text=True)
    value = command.stdout.strip()
    return value if command.returncode == 0 and re.fullmatch('[0-9a-f]{40,64}', value) else None


def collect(root):
    rows = []
    for name in INPUTS:
        path = root / name
        if path.is_symlink() or not path.is_file():
            raise ValueError('Missing regular build evidence input: ' + name)
        with path.open('rb') as stream:
            rows.append({'path': name, 'sha256': hashlib.file_digest(stream, 'sha256').hexdigest()})
    encoded = json.dumps(rows, sort_keys=True, separators=(',', ':')).encode()
    return {'schemaVersion': 1, 'inputMode': 'submitted-checkout',
            'sourceCommit': git_hash(root, 'HEAD'), 'sourceGitTree': git_hash(root, 'HEAD^{tree}'),
            'buildEntryInputs': rows, 'buildEntryInputSetSHA256': hashlib.sha256(encoded).hexdigest(),
            'historicalSourceManifestRewritten': False, 'provenanceAuthenticated': False,
            'compilationSucceeded': False, 'note': 'A null commit/tree means no .git metadata (this local recovery); real checkout runners record their own commit. SOURCE-MANIFEST.json is historical evidence, not a newly regenerated source attestation.'}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=ROOT)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    report = collect(args.root)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2) + '\n')
    print('Wrote submitted checkout provenance:', args.output)


if __name__ == '__main__':
    main()
