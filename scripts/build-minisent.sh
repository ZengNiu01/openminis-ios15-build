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
VERSION="${MINISENT_VERSION:-1.0}"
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
install -m 0755 Packaging/MinisEnt/minis-ent.sh "$PKG/usr/bin/minis-ent"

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
