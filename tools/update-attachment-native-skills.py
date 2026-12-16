#!/usr/bin/env python3
"""Regenerate bundled mappings only; never edit installed user skills."""
from pathlib import Path
import json,base64
root=Path(__file__).resolve().parents[1]
p=root/'docs/verification/adjustments-20261208/skills-inventory.json'
rows=json.loads(p.read_text())
# Inventory contains the reviewed native routing, including attachmentList,
# input_path and 禁止另建或切换项目. Never append stale agent-login instructions.
lines=['import Foundation','enum MinisApelinSkills {','    struct Entry { let name: String; let content: String; let files: [String: String] }','    private static func decode(_ value: String) -> String { String(data: Data(base64Encoded: value)!, encoding: .utf8)! }','    static let all: [Entry] = [']
def st(s):return json.dumps(s,ensure_ascii=False)
def enc(s):return 'decode('+st(base64.b64encode(s.encode()).decode())+')'
for row in rows:
    files=', '.join(st(k)+': '+enc(v) for k,v in row['files'].items()) or ':'
    lines.append('        Entry(name: '+st(row['name'])+', content: '+enc(row['content'])+', files: ['+files+']),')
lines+=['    ]','}']
(root/'src/ios/DevelopmentKit/MinisApelinSkills.swift').write_text('\n'.join(lines)+'\n')
p.write_text(json.dumps(rows,indent=2,ensure_ascii=False)+'\n')
print('Updated',len(rows),'built-in skill mappings; no installed user skill changed')
