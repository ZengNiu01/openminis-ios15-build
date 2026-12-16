#!/usr/bin/env bash
# Preserve full coordinator output and the original exit code, including preflight.
set -uo pipefail
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
cd "$ROOT" || exit 1
mkdir -p cloud-output/logs
case "${1:-}" in
  --check) LOG=cloud-output/logs/precheck-console.log ;;
  '') LOG=cloud-output/logs/build-console.log ;;
  *) echo 'Usage: bash scripts/cloud-diagnostics.sh [--check]' >&2; exit 64 ;;
esac
bash scripts/cloud-build.sh "$@" 2>&1 | tee "$LOG"
STATUS=${PIPESTATUS[0]}
if [[ "$STATUS" -ne 0 ]]; then
  python3 - "$LOG" <<'PY'
from pathlib import Path
import re,sys
lines=Path(sys.argv[1]).read_text(errors='replace').splitlines()
pattern=r'(?:^|\s)(?:fatal )?error:\s|\*\* BUILD FAILED \*\*|^ld:|^clang: error|^Traceback \('
matches=[i for i,line in enumerate(lines) if re.search(pattern,line)]
selected=set()
for i in matches[:30]:
    selected.update(range(max(0,i-2),min(len(lines),i+4)))
excerpt='\n'.join(lines[i] for i in sorted(selected)) if selected else '\n'.join(lines[-100:])
excerpt=excerpt[:24000].replace('%','%25').replace('\r','%0D').replace('\n','%0A')
print('::error title=Cloud build diagnostic::'+excerpt)
PY
fi
exit "$STATUS"
