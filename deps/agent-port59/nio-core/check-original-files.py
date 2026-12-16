#!/usr/bin/env python3
"""Read-only inventory recheck; platform readlink failures stay explicit."""
import hashlib,json,os
from pathlib import Path
B=Path(__file__).resolve().parent; R=B.parents[2]
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
c=json.loads((R/'deps/agent-swift59/catalog.json').read_text()); count=0; failures=[]
for p in c['packages']:
 assert sha(R/p['archive'])==p['archive_sha256']
 assert sha(R/p['inventory'])==p['inventory_sha256']
 inventory=json.loads((R/p['inventory']).read_text())
 for rel,expected in inventory.items():
  assert sha(R/p['source']/rel)==expected,(p['identity'],rel)
  count+=1
 for rel,expected in p['symlinks'].items():
  try:
   actual=os.readlink(R/p['source']/rel)
   assert actual==expected
  except OSError as e: failures.append({'package':p['identity'],'path':rel,'error':str(e)})
agent=R/'DevKit/Apelin/Packages/ApelinAgent'
snapshot=json.loads((R/'deps/agent-swift59/evidence/ApelinAgent-owned-files.json').read_text())
for rel,expected in snapshot.items():assert sha(agent/rel)==expected,rel
assert sha(R/c['lock_path'])==c['lock_sha256']
print(json.dumps({'objects':len(c['packages']),'regular_files_hash_verified':count,
 'agent_owned_files_hash_verified':len(snapshot),'agent_lock_unchanged':True,
 'source_archives_and_inventory_hashes_verified':True,'symlink_read_failures':failures,
 'complete_provenance_pass':not failures},indent=2))
raise SystemExit(78 if failures else 0)
