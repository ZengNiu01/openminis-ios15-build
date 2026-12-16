#!/bin/sh
# New formats stage only; does not rerun the five accepted modules.
set -u
project=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P) || exit 2
work=$(mktemp -d "${TMPDIR:-/tmp}/minis-formats.XXXXXX") || exit 2
work=$(CDPATH='' cd -- "$work" && pwd -P) || exit 2
compiler=${SWIFTC:-}
if [ -z "$compiler" ]; then compiler=$(command -v swiftc-5.9.2 2>/dev/null || true); fi
if [ -z "$compiler" ] && [ -n "${APELIN_TOOLCHAIN_BIN:-}" ] && [ -x "$APELIN_TOOLCHAIN_BIN/swiftc" ]; then compiler="$APELIN_TOOLCHAIN_BIN/swiftc"; fi
if [ -z "$compiler" ]; then compiler=$(command -v swiftc 2>/dev/null || true); fi
py=$(command -v python3 2>/dev/null || true)
code=78
if [ -n "$compiler" ] && [ -n "$py" ] && [ -n "${SDKROOT:-}" ]; then
    "$py" -B "$project/tools/devkit-direct-formats.py" --swiftc "$compiler" --sdk "$SDKROOT" --output "$work/build" --report "$work/formats-report.json" > "$work/acceptance.log" 2>&1
    code=$?
else
    printf 'Selected compiler, Python3 or SDKROOT missing.\n' > "$work/acceptance.log"
fi
printf 'compile-and-link-formats\t%s\n' "$code" > "$work/stages.tsv"
mkdir -p "$work/logs"
for file in "$work/build/"*.log; do
    if [ -f "$file" ]; then cp "$file" "$work/logs/"; fi
done
if [ -f "$work/formats-report.json" ]; then cp "$work/formats-report.json" "$work/logs/"; fi
tar -czf "$work/results.tar.gz" -C "$work" acceptance.log stages.tsv logs || exit 2
cat "$work/stages.tsv"
printf '\nReturn diagnostics: %s/results.tar.gz\n' "$work"
printf 'Unsigned link products were not executed; no installation or signing was performed.\n'
exit "$code"
