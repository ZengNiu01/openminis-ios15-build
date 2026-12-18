#!/usr/bin/env bash
# Builds com.zengniu.minisent.deb: a desktop app plus a setuid helper that
# re-signs the Minis binary so a privileged key can be tested without another
# cloud build.
#
# Kept separate from cloud-package.py on purpose: that packager validates the
# main app's exact structure (three extensions, no nested apps), and a second
# app inside it would have to be special-cased there. A standalone package is
# the smaller, safer change.
set -euo pipefail
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
cd "$ROOT"

OUT="$ROOT/cloud-output"
BUILD="$OUT/minisent-build"
PKG="$BUILD/root"
VERSION="${MINISENT_VERSION:-1.3}"
ARCH=iphoneos-arm64e
PKGID=com.zengniu.minisent

LDID=$(command -v ldid || true)
[[ -n "$LDID" ]] || { echo 'ldid is required to sign the helper app' >&2; exit 69; }
command -v dpkg-deb >/dev/null || { echo 'dpkg-deb is required' >&2; exit 69; }

rm -rf "$BUILD"
mkdir -p "$BUILD" "$PKG/Applications" "$PKG/usr/bin" "$PKG/DEBIAN"

echo '── compiling MinisEnt ──'
xcrun -sdk iphoneos swiftc \
    -target arm64-apple-ios15.0 \
    -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" \
    -O -parse-as-library \
    -framework UIKit -framework SwiftUI \
    Packaging/MinisEnt/MinisEntApp.swift \
    -o "$BUILD/MinisEnt"

APP="$PKG/Applications/MinisEnt.app"
mkdir -p "$APP"
cp "$BUILD/MinisEnt" "$APP/MinisEnt"
cp Packaging/MinisEnt/Info.plist "$APP/Info.plist"
printf 'APPL????' > "$APP/PkgInfo"

# Reuse the Minis icon set, which already holds the legacy sizes iOS 15 needs.
ICONS=src/ios/Assets.xcassets/AppIcon.appiconset
for pair in "Icon-60@2x.png:AppIcon60x60@2x.png" "Icon-60@3x.png:AppIcon60x60@3x.png"; do
    src=${pair%%:*}; dst=${pair##*:}
    [[ -f "$ICONS/$src" ]] || { echo "missing icon $ICONS/$src" >&2; exit 66; }
    cp "$ICONS/$src" "$APP/$dst"
done

chmod 755 "$APP/MinisEnt"

echo '── signing ──'
"$LDID" -S"$ROOT/Packaging/MinisEnt/MinisEnt.entitlements" "$APP/MinisEnt"
actual=$("$LDID" -e "$APP/MinisEnt")
printf '%s' "$actual" | grep -q 'com.apple.private.security.no-sandbox' \
    || { echo 'signed app lost its no-sandbox entitlement' >&2; exit 65; }

echo '── helper tool ──'
# A native binary, not a script: iOS ignores the setuid bit on interpreter
# scripts, so a shell helper would run as mobile and never be able to write the
# app bundle. -static-stdlib keeps the Swift runtime inside the helper, which
# has no app bundle of its own to load it from.
HELPER="$BUILD/minis-ent"
compile_helper() {
    xcrun -sdk iphoneos swiftc \
        -target arm64-apple-ios15.0 \
        -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" \
        -O "$@" \
        -framework Foundation \
        Packaging/MinisEnt/minis-ent.swift \
        -o "$HELPER"
}
if ! compile_helper -static-stdlib 2>"$BUILD/helper-static.log"; then
    # A static Swift runtime keeps the helper self-contained, which is what we
    # want on a bootstrap that may not carry libswift*.dylib. If this SDK has
    # no static library for it, fall back to a dynamic build and say so — a
    # helper that links at launch is still better than no helper at all.
    echo '── static Swift runtime unavailable; linking dynamically ──' >&2
    sed -n '1,20p' "$BUILD/helper-static.log" >&2
    compile_helper
fi

# The helper carries no entitlements: it gets its privilege from the setuid bit
# alone, and postinst applies that. Signing is still required for the kernel to
# start it.
"$LDID" -S "$HELPER"

install -m 0755 "$HELPER" "$PKG/usr/bin/minis-ent"
"$LDID" -e "$PKG/usr/bin/minis-ent" >/dev/null \
    || { echo 'helper signature is unreadable' >&2; exit 65; }
[[ "$(file -b "$PKG/usr/bin/minis-ent")" != *script* ]] \
    || { echo 'helper is still an interpreter script; setuid would be ignored' >&2; exit 65; }

echo '── package ──'
cp Packaging/MinisEnt/control "$PKG/DEBIAN/control"
# BSD sed needs `sed -i ''`; rewriting through Python keeps this portable
# between the macOS runner and a Linux shell.
python3 - "$PKG/DEBIAN/control" "$VERSION" "$ARCH" <<'PY'
import sys
path, version, arch = sys.argv[1:4]
lines = []
for line in open(path, encoding='utf-8'):
    if line.startswith('Version: '):
        line = f'Version: {version}\n'
    elif line.startswith('Architecture: '):
        line = f'Architecture: {arch}\n'
    lines.append(line)
open(path, 'w', encoding='utf-8').writelines(lines)
PY
install -m 0755 Packaging/MinisEnt/postinst "$PKG/DEBIAN/postinst"
printf '2.0\n' > "$PKG/DEBIAN/compat"

mkdir -p "$OUT/packages"
DEB="$OUT/packages/${PKGID}_${VERSION}_${ARCH}.deb"
dpkg-deb --root-owner-group -Zgzip --build "$PKG" "$DEB" >/dev/null
echo "built $(basename "$DEB")"
