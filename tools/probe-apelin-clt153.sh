#!/bin/sh
# Run in the ACTUAL Apelin project terminal on iPhone; no install/root changes.
# Prints only compiler/SDK diagnostic output, never provider/environment secrets.
set -u
printf '%s\n' 'Minis CLT15.3 device probe — not a complete application build'
if [ "$(uname -s)" != Darwin ]; then
    printf '%s\n' 'Run this in the native Apelin iOS terminal, not the Minis Alpine/iSH shell.' >&2
    exit 2
fi
if command -v sysctl >/dev/null 2>&1; then
    sysctl -n hw.machine 2>/dev/null || true
    sysctl -n kern.osproductversion 2>/dev/null || true
fi
if [ -n "${APELIN_TOOLCHAIN_BIN:-}" ]; then
    swiftc_bin="$APELIN_TOOLCHAIN_BIN/swiftc"
    clang_bin="$APELIN_TOOLCHAIN_BIN/clang"
else
    swiftc_bin=$(command -v swiftc 2>/dev/null || true)
    clang_bin=$(command -v clang 2>/dev/null || true)
fi
failed=0
printf '\n%s\n' '--- Native C compiler ---'
if [ -n "$clang_bin" ] && [ -x "$clang_bin" ]; then
    "$clang_bin" --version || failed=1
else
    printf '%s\n' 'Native clang missing.'
    failed=1
fi
printf '\n%s\n' '--- Native Swift compiler launch ---'
if [ -z "$swiftc_bin" ] || [ ! -x "$swiftc_bin" ]; then
    printf '%s\n' 'Native swiftc missing; C compiler availability does not establish Swift support.'
    exit 2
fi
"$swiftc_bin" --version
swift_status=$?
printf 'swiftc_version_exit=%s\n' "$swift_status"
if [ "$swift_status" -ne 0 ]; then
    printf '%s\n' 'Swift compiler did not start successfully. No source compilation attempted.'
    exit 2
fi
if [ -z "${SDKROOT:-}" ] || [ ! -d "$SDKROOT/System/Library/Frameworks/SwiftUI.framework" ]; then
    printf '%s\n' 'Select the installed iPhoneOS17.2 SDK in Apelin, then rerun; SDKROOT/SwiftUI is missing.'
    exit 2
fi
probe_dir=$(mktemp -d "${TMPDIR:-/tmp}/minis-clt153.XXXXXX") || exit 2
trap 'rm -rf "$probe_dir"' EXIT HUP INT TERM
cat > "$probe_dir/Probe.swift" <<'SWIFT'
import Foundation
import UIKit
import SwiftUI
struct MinisCompatibilityProbe: View {
    var body: some View { Text("Minis compiler probe") }
}
func minisProbeTask() async -> String { "probe" }
SWIFT
cat > "$probe_dir/Probe.m" <<'OBJC'
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
NSString *MinisCompatibilityProbeTitle(void) { return @"Minis compiler probe"; }
OBJC
printf '\n%s\n' '--- Actual selected-SDK Objective-C typecheck ---'
if [ -n "$clang_bin" ] && [ -x "$clang_bin" ]; then
    "$clang_bin" -target arm64-apple-ios16.0 -isysroot "$SDKROOT" -fobjc-arc -fmodules -fmodules-cache-path="$probe_dir/clang-cache" -fsyntax-only "$probe_dir/Probe.m" || failed=1
fi
printf '\n%s\n' '--- Actual selected-SDK SwiftUI typecheck ---'
"$swiftc_bin" -swift-version 5 -target arm64-apple-ios16.0 -sdk "$SDKROOT" -module-cache-path "$probe_dir/swift-cache" -typecheck "$probe_dir/Probe.swift"
swift_typecheck_status=$?
printf 'swiftui_typecheck_exit=%s\n' "$swift_typecheck_status"
if [ "$swift_typecheck_status" -ne 0 ]; then failed=1; fi
printf '\n%s\n' 'This probe checks compiler startup and small SDK imports only; full Minis/Apelin build is still unverified.'
if [ "$failed" -ne 0 ]; then exit 2; fi
exit 0
