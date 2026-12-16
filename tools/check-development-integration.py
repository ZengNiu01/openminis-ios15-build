from pathlib import Path
import subprocess,json,time,sys,shutil
root=Path(__file__).resolve().parents[1]
out=root/'docs/verification/integration-20261208/final-review'
out.mkdir(parents=True,exist_ok=True)
py=sys.executable
jobs=[('runtime-source',[py,'src/ios/DevelopmentKit/Tests/check_source.py']),('routed-input',[py,'src/ios/DevelopmentKit/Tests/test_routed_input.py']),('feature-wiring',[py,'src/ios/DevelopmentKit/Tests/test_feature_integration.py']),('external-approval-model',[py,'src/ios/DevelopmentKit/Tests/test_external_approval.py']),('environment',[py,'src/ios/DevelopmentKit/Tests/DevelopmentEnvironmentSourceTests.py']),('balance',[py,'src/ios/DevelopmentKit/Tests/DevelopmentEnvironmentBalanceSourceTests.py']),('native',[py,'tools/cloud-native-tests.py'])]
for suite in ['cloud-prepare','cloud-thin','cloud-package','build-identity','stage','devkit-build','minis-compile']:
 jobs.append((suite,[py,'-m','unittest','discover','-s',f'tools/{suite}-tests','-v']))
jobs += [('tool-count-compaction',[py,'src/ios/DevelopmentKit/Tests/test_tool_count_compaction.py']),('tool-automation-modes',[py,'src/ios/DevelopmentKit/Tests/test_tool_automation_modes.py'])]
jobs += [('ios15-adapters',[py,'src/ios/DevelopmentKit/Tests/test_ios15_adapters.py'])]
jobs += [('root-authorization',[py,'src/ios/DevelopmentKit/Tests/test_root_authorization.py'])]
jobs += [('navigation-runtime',[py,'src/ios/DevelopmentKit/Tests/test_navigation_runtime.py'])]
jobs += [('project-creation-runtime',[py,'src/ios/DevelopmentKit/Tests/test_project_creation_runtime.py'])]
jobs += [('attachment-native-build',[py,'src/ios/DevelopmentKit/Tests/test_attachment_native_build.py'])]
jobs += [('runtime-identity',[py,'tools/build-identity.py','--runtime-audit','--output',str(out/'identity.json')]),('cloud-wiring',[py,'scripts/cloud-validate.py']),('swift-syntax',[py,'tools/check-development-syntax.py']),('git-distribution',[py,'tools/check-git-distribution.py']),('shell-syntax',['bash','-n','scripts/cloud-build.sh','scripts/cloud-native.sh'])]
results=[]
for name,argv in jobs:
 start=time.monotonic()
 try:
  p=subprocess.run(argv,cwd=root,capture_output=True,timeout=180)
  text=(p.stdout+p.stderr).decode(errors='replace');code=p.returncode
 except subprocess.TimeoutExpired as exc: text='TIMEOUT '+str(exc);code=124
 (out/(name+'.log')).write_text(text)
 import re
 m=re.search(r'Ran (\d+) tests?',text)
 row={'name':name,'exitCode':code,'passed':code==0,'tests':int(m[1]) if m else None,'seconds':round(time.monotonic()-start,2)}
 results.append(row);print(json.dumps(row),flush=True)
report={'scope':'Portable source/schema/model/fixture tests. No Xcode/Apple SDK or device execution.','results':results,'failed':sum(not x['passed'] for x in results),'testsExecuted':sum(x['tests'] or 0 for x in results),'fullIOSBuildExecuted':False,'deviceTested':False}
(out/'report.json').write_text(json.dumps(report,indent=2)+'\n')
print('REPORT',json.dumps({k:v for k,v in report.items() if k!='results'}))
raise SystemExit(bool(report['failed']))
