#!/usr/bin/env python3
"""Fresh cumulative verification, without replacing earlier release evidence."""
from pathlib import Path
import subprocess, json, time, sys, re
root = Path(__file__).resolve().parents[1]
out = root / 'docs/verification/project-picker-direct-20261209'
out.mkdir(parents=True, exist_ok=True)
py = sys.executable
D = 'src/ios/DevelopmentKit/Tests/'
jobs = [('runtime-source', [py, D+'check_source.py']), ('routed-input', [py, D+'test_routed_input.py']),
        ('feature-wiring', [py, D+'test_feature_integration.py']), ('external-approval-model', [py, D+'test_external_approval.py']),
        ('environment', [py, D+'DevelopmentEnvironmentSourceTests.py']), ('balance', [py, D+'DevelopmentEnvironmentBalanceSourceTests.py']),
        ('native', [py, 'tools/cloud-native-tests.py'])]
for suite in ['cloud-prepare','cloud-thin','cloud-package','build-identity','stage','devkit-build','minis-compile']:
    jobs.append((suite, [py, '-m','unittest','discover','-s',f'tools/{suite}-tests','-v']))
for name in ['tool_count_compaction','tool_automation_modes','ios15_adapters','root_authorization','navigation_runtime','project_creation_runtime','attachment_native_build','project_picker_deletion']:
    jobs.append((name, [py, D+'test_'+name+'.py']))
jobs += [('runtime-identity', [py,'tools/build-identity.py','--runtime-audit','--output',str(out/'identity.json')]),
         ('cloud-wiring', [py,'scripts/cloud-validate.py']), ('git-distribution',[py,'tools/check-git-distribution.py']),
         ('shell-syntax',['bash','-n','scripts/cloud-build.sh','scripts/cloud-native.sh']),
         ('multiformat-native-contract',[py,'tools/test-source-archive-multiformat.py']),
         ('round2',[py,'tools/test-round2-integration.py']), ('round3',[py,'tools/test-project-picker-round3.py']),
         ('root-review',[py,'tools/test-root-review-fixes.py']),
         ('incremental-handoff-progress',[py,'tools/test-incremental-handoff-progress.py'])]
results=[]
for name, argv in jobs:
    start=time.monotonic()
    try:
        p=subprocess.run(argv,cwd=root,capture_output=True,timeout=180)
        text=(p.stdout+p.stderr).decode(errors='replace'); code=p.returncode
    except subprocess.TimeoutExpired as exc:
        text='TIMEOUT '+str(exc); code=124
    (out/(name+'.log')).write_text(text)
    match=re.search(r'Ran (\d+) tests?',text)
    row={'name':name,'exitCode':code,'passed':code==0,'tests':int(match[1]) if match else None,'seconds':round(time.monotonic()-start,2)}
    results.append(row); print(json.dumps(row),flush=True)
# Parse the shared cumulative syntax script, redirecting only its generated report.
source=(root/'tools/check-development-syntax.py').read_text()
source=source.replace("docs/verification/integration-20261208/swift-syntax.json", 'docs/verification/project-picker-direct-20261209/swift-syntax.json')
proc=subprocess.run([py,'-c', '__file__='+repr(str(root/'tools/check-development-syntax.py'))+'\n'+source],cwd=root,capture_output=True)
(out/'swift-syntax.log').write_bytes(proc.stdout+proc.stderr)
results.append({'name':'swift-syntax','exitCode':proc.returncode,'passed':proc.returncode==0,'tests':None})
report={'scope':'Portable source/schema/model/native-C fixture tests and Swift grammar. No Swift typecheck, Xcode/Apple SDK build or device execution.',
        'results':results,'failed':sum(not x['passed'] for x in results),'testsExecuted':sum(x['tests'] or 0 for x in results),
        'fullIOSBuildExecuted':False,'deviceTested':False,'userDeviceDeletionExecuted':False,
        'menuFixedOrderAvailableFromIOS':'16.0','ios15MenuOrderDeviceVerified':False,
        'compact30Migration':'stored compact30/50/70 -> compact90; compact100 -> compact200, written back to actual setting key',
        'automaticMenu':'name + description; keep 300/500 round labels; add 700 round continuation',
        'incrementalProgress':'new history entry counts + separate persistence step; no token/time percentage',
        'handoff':'persisted merged summary + bounded uncompacted tail, mode inheritance, zero count and duplicate guards'}
(out/'report.json').write_text(json.dumps(report,indent=2,ensure_ascii=False)+'\n')
print('REPORT',json.dumps({k:v for k,v in report.items() if k!='results'},ensure_ascii=False),flush=True)
raise SystemExit(bool(report['failed']))
