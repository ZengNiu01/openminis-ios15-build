from pathlib import Path
import sys, json, tempfile, importlib.util, traceback
sys.dont_write_bytecode=True
root=Path('/var/minis/workspace/mdv/DevKit/Apelin')
out=Path('/var/minis/workspace/project-create-review')
sys.path.insert(0,str(root/'Documents/Schemas/Tools'))
import apelin_schema as s
spec=importlib.util.spec_from_file_location('check_templates',root/'Extensions/Development/check-templates.py')
m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
results=[]
with tempfile.TemporaryDirectory(dir=out,prefix='reference-') as scratch:
    for ext in sorted((root/'Extensions/Development').glob('*/manifest.json')):
        manifest=s.load_json(ext)
        errors=s.validate_manifest(manifest)
        for t in manifest['templates']:
            errs=errors+s.check_template(ext.parent,t)
            dest=Path(scratch)/manifest['id']/t['id']
            dest.parent.mkdir(parents=True,exist_ok=True)
            try:
                s.instantiate(ext.parent,manifest,t,m.sample_values(manifest,t),dest)
                generated=s.load_json(dest/'apelin-project.json')
                errs+=s.validate_project(generated)
                digests=s.project_digests(dest)
                result={'template':manifest['id']+'/'+t['id'],'parameters':[{'name':p['name'],'kind':p['type'],'default':p.get('default')} for p in t['parameters']], 'errors':errs,'buildDigest':digests['build']['digest'],'packagingDigest':digests['packaging']['digest']}
            except Exception as e:
                result={'template':manifest['id']+'/'+t['id'],'errors':errs+[str(e)]}
            results.append(result)
            print(('PASS' if not result['errors'] else 'FAIL'),result['template'])
            for e in result['errors']: print(' ',e)
(out/'reference-results.json').write_text(json.dumps(results,ensure_ascii=False,indent=2)+'\n')
assert len(results)==6, len(results)
assert all(not r['errors'] for r in results), 'reference template validation failed'
print('6 templates validated/instantiated with upstream Python schema; no Swift/Xcode/device execution.')
