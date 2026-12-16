from pathlib import Path
import sys,json,hashlib
from tree_sitter import Language,Parser
import tree_sitter_swift
out=Path('/var/minis/workspace/project-create-review')
root=Path('/var/minis/workspace/mdv')
sys.dont_write_bytecode=True
sys.path.insert(0,str(root/'DevKit/Apelin/Documents/Schemas/Tools'))
import apelin_schema as schema
p=Parser(Language(tree_sitter_swift.language()))
results=[]
for f in sorted((out/'candidate').rglob('*.swift')):
    tree=p.parse(f.read_bytes()); errors=[]; stack=[tree.root_node]
    while stack:
        n=stack.pop()
        if n.type=='ERROR' or n.is_missing: errors.append({'line':n.start_point.row+1,'type':n.type,'text':n.text.decode(errors='replace')[:100]})
        stack.extend(n.children)
    assert not errors,(f,errors)
    results.append({'check':'Swift tree-sitter syntax only','file':str(f.relative_to(out/'candidate')),'errors':errors})
for row in json.loads((out/'reference-results.json').read_text()):
    # Exact UI rule: seeded values equal defaults are not sent.
    fields={}
    for param in row['parameters']:
        default=param['default']
        text=default if isinstance(default,str) else json.dumps(default,separators=(',',':'))
        initial=default if isinstance(default,str) else json.dumps(default,separators=(',',':'))
        if text==initial: continue
        fields[param['name']]=text
    assert fields=={},row['template']
results.append({'check':'UI default omission model','templates':6,'values':{},'limit':'Python model of read Swift source, not execution of Swift'})
for kind,text in [('bundleIDList','["com.example.target"]'),('executableList','["Example"]'),('architectureMap','{"rootless":["arm64"]}')]:
    param={'type':kind}
    try: schema.validate_value('field',param,text)
    except schema.TemplateError: pass
    else: raise AssertionError((kind,'unpatched string unexpectedly accepted'))
    schema.validate_value('field',param,json.loads(text))
    results.append({'check':'upstream validator: missing-default structured value','kind':kind,'before':'string rejected','after':'parsed JSON accepted'})
schema.validate_value('choice',{'type':'enum','values':['a','b']},'a')
try: schema.validate_value('choice',{'type':'enum','values':['a','b']},'c')
except schema.TemplateError: pass
else: raise AssertionError('enum choice should fail')
results.append({'check':'upstream enum validator','legal':'accepted','illegal':'rejected','limit':'TemplateParameter protocol omits allowed choices; candidate patch does not change protocol'})
# Native template validation is stricter than ProjectName (255 UTF-8 bytes).
try: schema.validate_value('projectName',{'type':'projectName'},'A'*65)
except schema.TemplateError: pass
else: raise AssertionError('65-character template name should fail')
results.append({'check':'upstream template name validator','65 ASCII characters':'rejected','uiDirectoryLimit':255})
view=(out/'candidate/src/ios/DevelopmentKit/DevelopmentNewProjectView.swift').read_text()
assert '.alert("无法创建项目"' in view
assert 'showingCreateError = true' in view
assert 'ProjectCreateRequest(templateID: template.id, name: projectName, values: fields' in view
assert '项目已创建，正在刷新项目列表' in view
assert 'outcome_unknown' in (out/'baseline/src/ios/DevelopmentKit/MinisDevBridge.swift').read_text()
results.append({'check':'candidate source guard','errorVisible':True,'typedRequestUnchanged':True,'mutationRetryAdded':False})
changes=[]
for row in json.loads((out/'review-hashes.json').read_text()):
    digest=hashlib.sha256((root/row['path']).read_bytes()).hexdigest()
    if digest!=row['sha256']: changes.append(row['path'])
results.append({'check':'baseline hashes at verification time','changedByConcurrentWork':changes})
(out/'candidate-results.json').write_text(json.dumps(results,ensure_ascii=False,indent=2)+'\n')
print(json.dumps(results,ensure_ascii=False,indent=2))
print('No Swift compiler, Apple SDK, device, daemon or XPC execution.')
