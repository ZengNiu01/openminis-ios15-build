#!/bin/sh
# Execute only in the native Apelin iOS shell. Does not install or register tools.
# RootHide discovery uses the native shell's PATH or an explicit absolute path;
# it never assumes /var/jb exists and never scans randomized bootstrap roots.
set -u
compiler=${MINIS_PROBE_SWIFTC:-}
sdk=${SDKROOT:-}
usage() {
    printf '%s\n' 'Usage: sh probe-swift592.sh [--swiftc /absolute/compiler] [--sdk /absolute/iPhoneOS.sdk]'
}
while [ "$#" -gt 0 ]; do
    case "$1" in
        --swiftc|--sdk)
            option=$1
            if [ "$#" -lt 2 ] || [ -z "$2" ]; then usage >&2; exit 2; fi
            case "$option" in --swiftc) compiler=$2 ;; --sdk) sdk=$2 ;; esac
            shift 2 ;;
        --help|-h) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done
printf '%s\n' 'Minis Swift 5.9.2 native probe; NOT a full application build'
if [ "$(uname -s)" != Darwin ]; then
    printf '%s\n' 'result=wrong_host; use the native Apelin iOS terminal, not Alpine/iSH'
    exit 2
fi
machine=$(sysctl -n hw.machine 2>/dev/null || true)
case "$machine" in
    iPhone*|iPad*|iPod*) printf 'device=%s\n' "$machine" ;;
    *) printf '%s\n' 'result=ios_device_unverified; run in the native iPhone/iPad Apelin terminal'; exit 2 ;;
esac
printf 'ios='; sysctl -n kern.osproductversion 2>/dev/null || true
if [ -z "$compiler" ]; then
    compiler=$(command -v swiftc-5.9.2 2>/dev/null || true)
    if [ -z "$compiler" ] && [ -n "${APELIN_TOOLCHAIN_BIN:-}" ]; then
        for candidate in "$APELIN_TOOLCHAIN_BIN/swiftc-5.9.2" "$APELIN_TOOLCHAIN_BIN/swiftc"; do
            if [ -f "$candidate" ] && [ -x "$candidate" ]; then compiler=$candidate; break; fi
        done
    fi
    if [ -z "$compiler" ]; then
        for candidate in /usr/bin/swiftc-5.9.2 /usr/lib/llvm-16/bin/swiftc; do
            if [ -f "$candidate" ] && [ -x "$candidate" ]; then compiler=$candidate; break; fi
        done
    fi
    if [ -z "$compiler" ]; then compiler=$(command -v swiftc 2>/dev/null || true); fi
fi
case "$compiler" in /*) ;; *) printf '%s\n' 'result=compiler_missing; pass --swiftc with the installed absolute path'; exit 2 ;; esac
if [ ! -f "$compiler" ] || [ ! -x "$compiler" ]; then
    printf '%s\n' 'result=compiler_not_executable'; exit 2
fi
printf 'compiler=%s\n' "$compiler"
version_output=$("$compiler" --version 2>&1)
version_status=$?
printf '%s\n' "$version_output"
printf 'swiftc_version_exit=%s\n' "$version_status"
if [ "$version_status" -ne 0 ]; then printf '%s\n' 'result=compiler_start_failed'; exit 2; fi
case "$version_output" in
    *'Swift version 5.9.2 ('*|*'Swift version 5.9.2') ;;
    *) printf '%s\n' 'result=compiler_version_mismatch; expected exactly 5.9.2; no SDK check attempted'; exit 2 ;;
esac
case "$sdk" in /*) ;; *) printf '%s\n' 'result=sdk_missing; select iPhoneOS17.2 in Apelin or pass --sdk'; exit 2 ;; esac
if [ ! -d "$sdk/System/Library/Frameworks/SwiftUI.framework" ]; then
    printf '%s\n' 'result=sdk_swiftui_missing'; exit 2
fi
printf 'sdk_path=%s\n' "$sdk"
umask 077
probe_dir=$(mktemp -d "${TMPDIR:-/tmp}/minis-swift592.XXXXXX") || exit 2
trap 'rm -rf "$probe_dir"' 0
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
if ! cat > "$probe_dir/Probe.swift" <<'SWIFT'
import Foundation
import UIKit
import SwiftUI
struct MinisSwift592Probe: View {
    var body: some View { Text("Minis Swift 5.9.2 probe") }
}
func minisSwift592AsyncProbe() async -> String { "probe" }
SWIFT
then
    printf '%s\n' 'result=probe_source_write_failed'; exit 2
fi
printf '%s\n' '--- Selected SDK: Foundation/UIKit/SwiftUI typecheck only ---'
"$compiler" -swift-version 5 -target arm64-apple-ios16.0 -sdk "$sdk" \
    -module-cache-path "$probe_dir/ModuleCache" -typecheck "$probe_dir/Probe.swift"
typecheck_status=$?
printf 'swiftui_typecheck_exit=%s\n' "$typecheck_status"
printf '%s\n' 'full_minis_build_verified=false' 'compiler_registered_or_installed_by_probe=false'
if [ "$typecheck_status" -ne 0 ]; then printf '%s\n' 'result=sdk_typecheck_failed'; exit 2; fi
printf '%s\n' 'result=selected_sdk_typecheck_passed; link/install/full-build remain untested'
exit 0
