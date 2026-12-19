from pathlib import Path
from tree_sitter import Language, Parser
import tree_sitter_swift
import sys, collections

root = Path(__file__).resolve().parents[1]
p = Parser(Language(tree_sitter_swift.language()))

targets = []
for base in ['src/ios', 'DevKit/Apelin/Packages']:
    targets.extend(sorted((root / base).rglob('*.swift')))

errs = []
dup_report = []
for f in targets:
    if '.build' in f.parts:
        continue
    src = f.read_bytes()
    t = p.parse(src)
    found = []
    def walk(n):
        if n.type == 'ERROR' or n.is_missing:
            found.append((n.start_point[0] + 1, n.type))
        for c in n.children:
            walk(c)
    walk(t.root_node)
    if found:
        errs.append((str(f.relative_to(root)), found[:4]))

print(f'files={len(targets)} with_error={len(errs)}')
for name, f in errs:
    print(' ', name, f)

# 重复的顶层 func 名（同文件内），用于抓整段替换留下的残骸
for f in targets:
    if '.build' in f.parts:
        continue
    text = f.read_text(errors='ignore')
    names = collections.Counter()
    for line in text.splitlines():
        s = line.strip()
        if s.startswith('func ') or s.startswith('private func ') or s.startswith('static func ') \
           or s.startswith('public func ') or s.startswith('private static func '):
            head = s.split('(')[0].split()
            if len(head) >= 2:
                names[head[-1]] += 1
    dups = {k: v for k, v in names.items() if v > 1}
    if dups:
        dup_report.append((str(f.relative_to(root)), dups))

print(f'\n-- same-file duplicate func names: {len(dup_report)} files')
for name, dups in dup_report[:25]:
    print(' ', name, dups)
