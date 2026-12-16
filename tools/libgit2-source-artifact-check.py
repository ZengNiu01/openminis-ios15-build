#!/usr/bin/env python3
"""Ensure generated native build artifacts stay outside the source deliverable."""
import json,pathlib
ROOT=pathlib.Path(__file__).resolve().parents[1]
BASE=ROOT/'deps/libgit2-source'
bad=[]; count=0
for p in BASE.rglob('*'):
    if not p.is_file() or p.is_symlink(): continue
    count+=1
    with p.open('rb') as f: header=f.read(8)
    if header[:4]==b'\x7fELF' or header==b'!<arch>\n' or p.suffix in ('.o','.a','.so','.pyc'): bad.append(str(p.relative_to(ROOT)))
result={'status':'PASS' if not bad else 'FAIL','files_scanned':count,'generated_native_artifacts':bad,'source_build_directory_absent':not (BASE/'build').exists(),'external_runtime_assets':str(ROOT.parent/'completion-1556/libgit2-build'),'scope':'Source archives and original test fixture data remain; no generated ELF/object/archive library output is allowed here.'}
(BASE/'evidence/source-artifact-check.json').write_text(json.dumps(result,indent=2)+'\n')
print(json.dumps(result,indent=2))
raise SystemExit(bool(bad) or (BASE/'build').exists())
