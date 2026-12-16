#!/bin/bash

# Build libgit2 for one xcframework variant.
# Usage: ./build-variant.sh <variant> <output_dir>
#
# Produces, under <output_dir>/<variant>:
#   include/{git2.h,git2/,module.modulemap}
#   lib/libgit2.a   fat static archive, libgit2's bundled deps included
#
# Everything here is static. Consumers that want a dynamic framework get it
# from the .dynamic product in Package.swift, which links this archive into a
# dylib SwiftPM builds itself.

set -e

cd "$(dirname "$0")/.."
if [ ! -f .root ]; then
    echo "[*] malformed project structure"
    exit 1
fi
ROOT_DIR=$(pwd)

VARIANT=$1
OUTPUT_DIR=$2

if [ -z "$VARIANT" ] || [ -z "$OUTPUT_DIR" ]; then
    echo "Usage: $0 <variant> <output_dir>"
    exit 1
fi

# arm64 only, plus arm64e on device. Every Mac and every simulator host that
# can run a current Xcode is Apple silicon or can use Rosetta for the rest; the
# consumers this exists for are an iOS app and its Mac host tests.
case "$VARIANT" in
macosx)          SYSTEM_NAME=Darwin SDK=macosx          ARCHS="arm64"       MIN_VERSION=11.0 ;;
iphoneos)        SYSTEM_NAME=iOS    SDK=iphoneos        ARCHS="arm64 arm64e" MIN_VERSION=15.0 ;;
iphonesimulator) SYSTEM_NAME=iOS    SDK=iphonesimulator ARCHS="arm64"       MIN_VERSION=15.0 ;;
*)
    echo "[!] unknown variant: $VARIANT"
    exit 1
    ;;
esac

# libgit2 probes for regcomp_l, which the iOS SDK marks unavailable, and then
# falls back to compiling its bundled PCRE2 -- a second regex engine in the
# archive for no reason. Plain POSIX regcomp is what libgit2 itself picks on
# iOS when the probe does succeed; name it so it always does. macOS keeps
# the probe's answer, regcomp_l.
REGEX_ARGS=()
if [ "$SYSTEM_NAME" = "iOS" ]; then
    REGEX_ARGS=(-DREGEX_BACKEND=regcomp)
fi

SDKROOT=$(xcrun --sdk "$SDK" --show-sdk-path)

SRC_DIR="$ROOT_DIR/build/src"
if [ ! -d "$SRC_DIR/libgit2" ]; then
    echo "[!] missing source: $SRC_DIR/libgit2 (run Script/fetch-upstream.sh)"
    exit 1
fi

if command -v ninja >/dev/null 2>&1; then
    GENERATOR=(-G Ninja)
else
    GENERATOR=(-G "Unix Makefiles")
fi

BEGIN_TIME=$(date +%s)
echo "========================================"
echo "[*] variant: $VARIANT"
echo "[*] system:  $SYSTEM_NAME"
echo "[*] sdk:     $SDK"
echo "[*] archs:   $ARCHS"
echo "[*] min:     $MIN_VERSION"
echo "========================================"

WORK_DIR="$ROOT_DIR/build/work/$VARIANT"
rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"

ARCH_PREFIXES=()

for ARCH in $ARCHS; do
    echo "----------------------------------------"
    echo "==> $VARIANT $ARCH"
    echo "----------------------------------------"

    PREFIX="$WORK_DIR/$ARCH"
    rm -rf "$PREFIX"
    mkdir -p "$PREFIX"

    LIBGIT2_ARGS=(
        "${GENERATOR[@]}"
        -DCMAKE_BUILD_TYPE=Release
        -DCMAKE_SYSTEM_NAME="$SYSTEM_NAME"
        -DCMAKE_OSX_SYSROOT="$SDK"
        -DCMAKE_OSX_ARCHITECTURES="$ARCH"
        -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN_VERSION"
        -DCMAKE_INSTALL_PREFIX="$PREFIX"
        # The public API is marked visibility("default") by GIT_EXTERN, so
        # hiding the rest keeps llhttp_*, xdl_* and the sha1dc entry points out
        # of a dylib built from this archive.
        -DCMAKE_C_VISIBILITY_PRESET=hidden
        # libgit2 strips the build directory from __FILE__ only in its own
        # assertions; this keeps the CI runner's checkout path out of every
        # object, the asserts and any other __FILE__ alike.
        -DCMAKE_C_FLAGS="-ffile-prefix-map=$ROOT_DIR=."
        -DBUILD_SHARED_LIBS=OFF
        -DBUILD_TESTS=OFF
        -DBUILD_CLI=OFF
        -DBUILD_EXAMPLES=OFF
        -DBUILD_FUZZERS=OFF
        # HTTPS through the platform: SecureTransport for TLS, CommonCrypto for
        # SHA-256. No OpenSSL or mbedTLS to vendor, patch and keep current, and
        # certificates are checked against the system trust store.
        -DUSE_HTTPS=SecureTransport
        -DUSE_SHA1=CollisionDetection
        -DUSE_SHA256=CommonCrypto
        # SSH by running the system's ssh binary rather than libssh2, which has
        # no CommonCrypto or SecureTransport backend and would need a whole
        # TLS library just for itself.
        -DUSE_SSH=exec
        # NTLM and SPNEGO are for corporate HTTP proxies; neither is needed to
        # talk to a forge, and ntlmclient ships without a licence file.
        -DUSE_NTLMCLIENT=OFF
        -DUSE_GSSAPI=OFF
        -DUSE_HTTP_PARSER=builtin
        # zlib from the SDK. Naming it here keeps find_package from picking a
        # Homebrew macOS libz for an iOS build.
        -DUSE_BUNDLED_ZLIB=OFF
        -DZLIB_INCLUDE_DIR="$SDKROOT/usr/include"
        -DZLIB_LIBRARY="$SDKROOT/usr/lib/libz.tbd"
        "${REGEX_ARGS[@]}"
    )

    echo "[*] building libgit2"
    cmake -S "$SRC_DIR/libgit2" -B "$WORK_DIR/build-libgit2-$ARCH" "${LIBGIT2_ARGS[@]}" \
        >"$WORK_DIR/configure-$ARCH.log" || {
        cat "$WORK_DIR/configure-$ARCH.log"
        exit 1
    }
    # The feature summary is the only place a silently missing backend shows.
    sed -n '/-- Enabled features:/,/^-- Configuring done/p' "$WORK_DIR/configure-$ARCH.log"
    cmake --build "$WORK_DIR/build-libgit2-$ARCH" --target install >/dev/null

    ARCH_PREFIXES+=("$PREFIX")
done

DEST="$OUTPUT_DIR/$VARIANT"
rm -rf "$DEST"
mkdir -p "$DEST/lib" "$DEST/include"

echo "[*] creating fat binary in $DEST"
LIPO_INPUTS=()
for PREFIX in "${ARCH_PREFIXES[@]}"; do
    LIPO_INPUTS+=("$PREFIX/lib/libgit2.a")
done
lipo -create "${LIPO_INPUTS[@]}" -output "$DEST/lib/libgit2.a"
lipo -info "$DEST/lib/libgit2.a"

cp "${ARCH_PREFIXES[0]}/include/git2.h" "$DEST/include/git2.h"
cp -R "${ARCH_PREFIXES[0]}/include/git2" "$DEST/include/git2"

# Inside a framework there is no include path that ends above git2/, so the
# headers that spell their siblings "git2/common.h" -- every one under
# git2/sys/, reached from git2.h through deprecated.h -- fail to build the
# module ("'git2/common.h' file not found"). Rewrite those to paths relative
# to the including file. git2.h itself sits above git2/ and keeps its spelling.
find "$DEST/include/git2" -name '*.h' | while read -r header; do
    relative=${header#"$DEST/include/git2/"}
    up=""
    depth=$(echo "$relative" | tr -cd '/' | wc -c | tr -d ' ')
    # Not seq: BSD seq 1 0 counts down and prints two lines.
    while [ "$depth" -gt 0 ]; do
        up="../$up"
        depth=$((depth - 1))
    done
    sed -i '' -E "s|^(#[[:space:]]*include[[:space:]]*)\"git2/|\1\"$up|" "$header"
done
if grep -rEn '^#[[:space:]]*include[[:space:]]*"git2/' "$DEST/include/git2"; then
    echo "[!] git2/-prefixed includes left under include/git2"
    exit 1
fi

# git2.h is the whole public API; git2/sys/ is for writing backends and
# transports and is reached with an explicit include when it is wanted.
cat >"$DEST/include/module.modulemap" <<'MODULEMAP'
module libgit2 {
    header "git2.h"
    link "z"
    link "iconv"
    link framework "CoreFoundation"
    link framework "Security"
    export *
}
MODULEMAP

# The notices travel with the build output: CI merges the xcframework on a
# runner that never cloned libgit2.
mkdir -p "$DEST/licenses"
cp "$SRC_DIR/libgit2/COPYING" "$DEST/licenses/libgit2-COPYING.txt"
cp "$SRC_DIR/libgit2/deps/llhttp/LICENSE-MIT" "$DEST/licenses/llhttp-LICENSE-MIT.txt"

rm -rf "$WORK_DIR"

ELAPSED_TIME=$(($(date +%s) - BEGIN_TIME))
echo "[*] $VARIANT finished in ${ELAPSED_TIME}s"
