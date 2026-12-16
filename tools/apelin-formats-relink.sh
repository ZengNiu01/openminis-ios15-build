#!/bin/sh
# Reuse the prior successful module/object outputs; never recompile sources.
set -u
project=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P) || exit 2
work=$(mktemp -d "${TMPDIR:-/tmp}/minis-relink.XXXXXX") || exit 2
work=$(CDPATH='' cd -- "$work" && pwd -P) || exit 2
py=$(command -v python3 2>/dev/null || true)
code=78
if [ -n "$py" ] && [ -n "${SDKROOT:-}" ]; then
    if [ -n "${FORMATS_PREVIOUS_REPORT:-}" ]; then
        "$py" -B "$project/tools/apelin-formats-relink.py" --sdk "$SDKROOT" --previous "$FORMATS_PREVIOUS_REPORT" --output "$work/relink" > "$work/acceptance.log" 2>&1
    else
        "$py" -B "$project/tools/apelin-formats-relink.py" --sdk "$SDKROOT" --output "$work/relink" > "$work/acceptance.log" 2>&1
    fi
    code=$?
else
    printf 'Python3 or selected SDKROOT missing.\n' > "$work/acceptance.log"
fi
mkdir -p "$work/logs"
for file in "$work/relink/"*.log "$work/relink/relink-report.json"; do
    if [ -f "$file" ]; then cp "$file" "$work/logs/"; fi
done
printf 'relink-only\t%s\n' "$code" > "$work/stages.tsv"
tar -czf "$work/results.tar.gz" -C "$work" acceptance.log stages.tsv logs || exit 2
cat "$work/stages.tsv"
printf '\nReturn diagnostics: %s/results.tar.gz\n' "$work"
printf 'No production source recompiled; no products executed or installed.\n'
exit "$code"
