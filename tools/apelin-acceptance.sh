#!/bin/sh
# Native device acceptance. No install, signing, registration, or source edits.
set -u
project=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P) || exit 2
work=$(mktemp -d "${TMPDIR:-/tmp}/minis-acceptance.XXXXXX") || exit 2
# iOS /var and /tmp commonly traverse aliases. Use the physical directory
# rather than weakening resource-producer symlink/path checks.
work=$(CDPATH='' cd -- "$work" && pwd -P) || exit 2
failed=0
log="$work/acceptance.log"
status="$work/stages.tsv"
printf 'stage\texit\n' > "$status"
run_stage() {
    stage=$1
    shift
    printf '\n=== %s ===\n' "$stage" >> "$log"
    "$@" >> "$log" 2>&1
    code=$?
    if [ "$code" -ne 0 ]; then failed=1; fi
    printf '%s\t%s\n' "$stage" "$code" >> "$status"
    printf '%s: exit %s\n' "$stage" "$code"
    return 0
}
printf 'Project: %s\nOutput: %s\n' "$project" "$work"
uname -srm > "$log"
if [ "$(uname -s)" != Darwin ]; then
    printf 'Native Darwin required; no compilation attempted.\n' >> "$log"
    printf 'native-host\t78\n' >> "$status"
else
    swiftc=${SWIFTC:-}
    if [ -z "$swiftc" ]; then swiftc=$(command -v swiftc-5.9.2 2>/dev/null || true); fi
    if [ -z "$swiftc" ] && [ -n "${APELIN_TOOLCHAIN_BIN:-}" ] && [ -x "$APELIN_TOOLCHAIN_BIN/swiftc" ]; then swiftc="$APELIN_TOOLCHAIN_BIN/swiftc"; fi
    if [ -z "$swiftc" ]; then swiftc=$(command -v swiftc 2>/dev/null || true); fi
    if [ -n "$swiftc" ]; then run_stage swift-version "$swiftc" --driver-mode=swiftc --version; else failed=1; printf 'swift-version\t78\n' >> "$status"; fi
    swift=${SWIFT:-}
    if [ -z "$swift" ] && [ -n "$swiftc" ] && [ -x "$(dirname -- "$swiftc")/swift" ]; then swift="$(dirname -- "$swiftc")/swift"; fi
    if [ -z "$swift" ]; then swift=$(command -v swift-5.9.2 2>/dev/null || true); fi
    if [ -z "$swift" ]; then swift=$(command -v swift 2>/dev/null || true); fi
    swiftbuild=${SWIFT_BUILD:-}
    if [ -z "$swiftbuild" ]; then swiftbuild=$(command -v swift-build 2>/dev/null || true); fi
    if [ -z "$swiftbuild" ] && [ -n "$swiftc" ] && [ -x "$(dirname -- "$swiftc")/swift-build" ]; then swiftbuild="$(dirname -- "$swiftc")/swift-build"; fi
    if [ -n "$swiftbuild" ]; then
        run_stage swiftpm-help "$swiftbuild" --help
    else
        printf 'swiftpm-help\t78\n' >> "$status"
        printf 'Independent swift-build missing; a working swiftc does not establish SwiftPM availability.\n' >> "$log"
    fi
    sdk=${SDKROOT:-}
    if [ -n "$sdk" ] && [ -d "$sdk" ]; then printf 'SDKROOT: %s\n' "$sdk" >> "$log"; else printf 'sdk-selected\t78\n' >> "$status"; fi
    for tool in actool ibtool; do
        exe=$(command -v "$tool" 2>/dev/null || true)
        if [ -z "$exe" ] && [ -n "${APELIN_TOOLCHAIN_BIN:-}" ] && [ -x "$APELIN_TOOLCHAIN_BIN/$tool" ]; then exe="$APELIN_TOOLCHAIN_BIN/$tool"; fi
        if [ -n "$exe" ]; then run_stage "$tool-version" "$exe" --version; else printf '%s-version\t78\n' "$tool" >> "$status"; fi
    done
    py=$(command -v python3 2>/dev/null || true)
    if [ -z "$py" ]; then
        printf 'Python3 missing; complete source assembly not attempted.\n' >> "$log"
        printf 'source-assembly\t78\n' >> "$status"
    else
        run_stage python-modules "$py" -c 'import hashlib, json, pathlib, tarfile, zipfile; print("Standard-library assembly prerequisites available; no tree_sitter required")'
        if [ -n "$swiftc" ] && [ -n "$sdk" ] && [ -d "$sdk" ]; then
            run_stage compile-direct-modules "$py" -B "$project/tools/devkit-direct-modules.py" --swiftc "$swiftc" --sdk "$sdk" --output "$work/direct-modules" --report "$work/direct-modules-report.json"
        else
            printf 'compile-direct-modules\t78\n' >> "$status"
        fi
        if [ -f "$project/deps/agent-port59/agent-kwwk/assemble.py" ]; then
            run_stage assemble-agent "$py" -B "$project/deps/agent-port59/agent-kwwk/assemble.py" --output "$work/assembled"
        else
            printf 'assemble-agent\t78\n' >> "$status"
            printf 'Source assembly entry missing. Overlay the complete agent-port59 folder into this project root.\n' >> "$log"
        fi
        if [ -f "$work/assembled/agent-kwwk-assembly.json" ] && [ -n "$swift" ] && [ -n "$swiftbuild" ] && [ -n "$swiftc" ] && [ -n "$sdk" ] && [ -d "$sdk" ]; then
            run_stage compile-agent "$py" -B "$project/tools/agent-kwwk-tests/run_native.py" --assembled "$work/assembled" --swift "$swift" --swift-build "$swiftbuild" --swiftc "$swiftc" --sdk "$sdk" --triple arm64-apple-ios16.0
        else
            printf 'compile-agent\t78\n' >> "$status"
            printf 'Compile prerequisites absent; see assembly log and selected SDK/SwiftPM.\n' >> "$log"
        fi
        printf '{}\n' > "$work/empty-provider.json"
        run_stage resource-recipe "$py" -B "$project/tools/minis-resources.py" recipe --root "$project" --empty-provider-config "$work/empty-provider.json" --output "$work/resource-recipe.json"
    fi
fi
printf '\nNo installation/signing/device-runtime acceptance was performed.\n' >> "$log"
# Return diagnostic logs only: no whole source tree, environment dump, cache or
# user provider configuration. Compiler diagnostics can still contain paths.
if [ -d "$work/assembled/native-agent-kwwk59" ]; then cp -R "$work/assembled/native-agent-kwwk59" "$work/compiler-logs"; fi
mkdir -p "$work/direct-logs"
if [ -f "$work/direct-modules-report.json" ]; then cp "$work/direct-modules-report.json" "$work/direct-logs/"; fi
for file in "$work/direct-modules/"*.log; do
    if [ -f "$file" ]; then cp "$file" "$work/direct-logs/"; fi
done
if command -v tar >/dev/null 2>&1; then
    bundle="$work/results.tar.gz"
    if [ -d "$work/compiler-logs" ]; then
        tar -czf "$bundle" -C "$work" acceptance.log stages.tsv direct-logs compiler-logs
    else
        tar -czf "$bundle" -C "$work" acceptance.log stages.tsv direct-logs
    fi
    printf '\nReturn these diagnostics: %s\n' "$bundle"
fi
printf '\nStage results:\n'
cat "$status"
printf '\nDetailed log: %s\n' "$log"
tab=$(printf '\t')
while IFS="$tab" read -r stage code; do
    if [ "$stage" != stage ] && [ "$code" != 0 ]; then failed=1; fi
done < "$status"
if [ "$failed" -ne 0 ]; then
    printf '\nAcceptance incomplete; diagnostics collected.\n'
    exit 2
fi
printf '\nDiagnostic stages passed; full application/device acceptance still pending.\n'
exit 0
