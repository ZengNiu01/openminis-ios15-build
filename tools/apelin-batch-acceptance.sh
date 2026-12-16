#!/bin/sh
# Batch: relink accepted objects + compile seven new production modules.
set -u
project=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P) || exit 2
work=$(mktemp -d "${TMPDIR:-/tmp}/minis-batch.XXXXXX") || exit 2
work=$(CDPATH='' cd -- "$work" && pwd -P) || exit 2
py=$(command -v python3 2>/dev/null || true)
compiler=${SWIFTC:-}
if [ -z "$compiler" ]; then compiler=$(command -v swiftc-5.9.2 2>/dev/null || true); fi
if [ -z "$compiler" ] && [ -n "${APELIN_TOOLCHAIN_BIN:-}" ] && [ -x "$APELIN_TOOLCHAIN_BIN/swiftc" ]; then compiler="$APELIN_TOOLCHAIN_BIN/swiftc"; fi
if [ -z "$compiler" ]; then compiler=$(command -v swiftc 2>/dev/null || true); fi
if [ -z "$py" ] || [ -z "$compiler" ] || [ -z "${SDKROOT:-}" ]; then
    printf 'Python3, selected Swift compiler and SDKROOT are required.\n'
    exit 2
fi
printf 'Batch output: %s\n' "$work"
if [ -n "${FORMATS_PREVIOUS_REPORT:-}" ]; then
    "$py" -B "$project/tools/apelin-formats-relink.py" --sdk "$SDKROOT" --previous "$FORMATS_PREVIOUS_REPORT" --output "$work/relink" > "$work/relink-stage.log" 2>&1
else
    "$py" -B "$project/tools/apelin-formats-relink.py" --sdk "$SDKROOT" --output "$work/relink" > "$work/relink-stage.log" 2>&1
fi
linkcode=$?
printf 'relink-formats\t%s\n' "$linkcode" > "$work/stages.tsv"
printf 'relink-formats: exit %s\n' "$linkcode"
# Always try unrelated compilation even when relinking failed.
"$py" -B "$project/tools/apelin-batch-next.py" --swiftc "$compiler" --sdk "$SDKROOT" --output "$work/compile" > "$work/compile-stage.log" 2>&1
compilecode=$?
printf 'compile-next-batch\t%s\n' "$compilecode" >> "$work/stages.tsv"
mkdir -p "$work/logs"
for dir in "$work/relink" "$work/compile"; do
    if [ -d "$dir" ]; then
        for file in "$dir/"*.log "$dir/"*-report.json; do
            if [ -f "$file" ]; then cp "$file" "$work/logs/"; fi
        done
    fi
done
tar -czf "$work/results.tar.gz" -C "$work" stages.tsv relink-stage.log compile-stage.log logs || exit 2
cat "$work/stages.tsv"
printf '\nReturn diagnostics: %s/results.tar.gz\n' "$work"
printf 'No signing, installation or product execution. Retain earlier temporary compilation folders.\n'
if [ "$linkcode" -ne 0 ] || [ "$compilecode" -ne 0 ]; then exit 2; fi
exit 0
