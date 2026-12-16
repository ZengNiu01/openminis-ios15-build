from pathlib import Path
import json,re,hashlib,shutil
R=Path(__file__).resolve().parents[1]
O=R/'docs/verification/source-archive-multiformat-20261209'
report=json.loads((R/'docs/verification/integration-20261208/final-review/report.json').read_text())
assert report['failed']==0 and report['testsExecuted']==291
assert 'REPORT ' in (O/'standard-regression.log').read_text()
for name,count in [('rate-retry',19),('round2',4),('round3',8),('root-review',6),('native-format-tests',13)]:
 text=(O/(name+'.log')).read_text();assert re.search(r'Ran '+str(count)+r' tests?',text) and re.search(r'^OK$',text,re.M),name
text=(O/'compaction.log').read_text();assert len(re.findall(r'^PASS:',text,re.M))==23 and 'SKIP:' in text
syntax=json.loads((R/'docs/verification/integration-20261208/swift-syntax.json').read_text());assert not syntax['newErrors']
S=R/'DevKit/Apelin/Packages/ApelinKit'
fixture=S/'Tests/ApelinEnvironmentTests/SourceArchiveTests.swift'
assert len(re.findall(r'func test',fixture.read_text()))==21
rows=[]
for path in list((S/'Sources/ApelinEnvironment').glob('Source*.swift'))+[S/'Sources/ApelinEnvironment/ArchiveExtractor.swift',fixture,R/'src/ios/DevelopmentKit/DevelopmentProviderBalance.swift',R/'src/ios/Providers/Quota/QuotaStore.swift']:
 rows.append({'path':str(path.relative_to(R)),'sha256':hashlib.sha256(path.read_bytes()).hexdigest()})
value={'scope':'Current production source contracts, compiled local C libarchive/zlib control-flow probe and source syntax. No production Swift typecheck/build/run or Xcode/device execution.', 'standardTests':291,'standardFailed':0,'rateRetryTests':19,'round2':4,'round3':8,'rootReview':6,'nativeCAndSourceContractTests':13,'nativeCDecoderInvocations':60,'compactionSourceChecks':15,'compactionSyntaxChecks':8,'productionSwiftFixtureTotal':21,'productionSwiftFixtureNew':13,'productionSwiftExecution':'SKIP: swiftc/Xcode/Apple SDK unavailable','sourceRows':rows,'titleBalance':{'foregroundNormalIntervalSeconds':60,'errorCooldownPreserved':True,'verification':'source/grammar only; not device lifecycle/network measurements'}}
(O/'REPORT.json').write_text(json.dumps(value,indent=2)+'\n')
print(json.dumps({k:v for k,v in value.items() if k!='sourceRows'},indent=2))
