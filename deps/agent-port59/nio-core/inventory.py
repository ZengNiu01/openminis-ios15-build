#!/usr/bin/env python3
"""Record candidates, upstream inventories, API callsites and unported syntax."""
import hashlib,json,re,subprocess
from pathlib import Path
B=Path(__file__).resolve().parent; R=B.parents[2]
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
source=json.loads((R/'deps/main-swift/catalog.json').read_text())
packages=[]
for identity in ['swift-collections','swift-atomics','swift-system']:
 p=next(p for p in source['packages'] if p['identity']==identity)
 inventory=R/p['inventoryPath']; entries=json.loads(inventory.read_text()); count=0
 for e in entries:
  if e['kind']=='file' and e.get('included',True):
   f=R/p['sourcePath']/e['path']
   assert sha(f)==e['sha256'],str(f)
   count+=1
 packages.append({k:p[k] for k in ['identity','version','revision','sourcePath','inventoryPath']} |
  {'inventory_sha256':sha(inventory),'files_verified':count,
   'allowed_by_NIO_2_98':True,'SwiftPM_resolver_result':False})
(B/'candidate-dependencies.json').write_text(json.dumps({'schema':1,'packages':packages,
 'status':'range_valid_candidate_not_resolved_not_semantically_compiled',
 'range_evidence':{'NIO':'deps/agent-swift59/nm/Package.swift:624-626',
 'kwwk':'deps/agent-swift59/upstream/kwwk/Package.swift:34,56',
 'HTTP2':'deps/agent-swift59/upstream/swift-nio-http2/Package.swift:39-40'},
 'target_edges':{'NIOCore':['NIOConcurrencyHelpers','_NIOBase64','CNIOOpenBSD','CNIODarwin','CNIOLinux','CNIOWindows','CNIOWASI','_NIODataStructures','DequeModule','Atomics'],
 'SystemPackage':'Not a direct NIOCore dependency; filesystem targets declare it.'}},indent=2)+'\n')
port=json.loads((B/'port.json').read_text())
names=sorted(set(a['name'] for a in port['apis']))
roots=['deps/agent-swift59/nm/Sources','deps/agent-swift59/nm/Tests',
 'deps/agent-swift59/upstream/kwwk/Sources','DevKit/Apelin/Packages/ApelinAgent/Sources']
result=subprocess.run(['rg','-n',r'\b('+'|'.join(names)+r')\s*(\(|\{)']+roots,cwd=R,capture_output=True,text=True)
(B/'evidence/call-sites.log').write_text(result.stdout+result.stderr)
result=subprocess.run(['rg','-n',r'throws\(|sending |#isolation|nonisolated\(unsafe\)|@retroactive|Lifetimes|MemberImportVisibility',
 'deps/agent-swift59/nm/Sources','deps/agent-swift59/nm/Package.swift'],cwd=R,capture_output=True,text=True)
(B/'evidence/remaining-syntax-candidates.log').write_text(result.stdout+result.stderr)
print(json.dumps({'candidate_packages':packages,'callsite_log_lines':len((B/'evidence/call-sites.log').read_text().splitlines()),
 'syntax_log':'raw candidates require conditional/target review, not all active on Swift5.9/iOS'}))
