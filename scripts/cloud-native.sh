#!/usr/bin/env bash
# Native iOS device dependencies. No installation, signing, or package resolution.
set -euo pipefail
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
BUILD=${CLOUD_NATIVE_BUILD:-"$ROOT/build/cloud-native"}
CACHE=${CLOUD_NATIVE_CACHE:-"$ROOT/build/cloud-native-downloads"}
WORK="$BUILD/work"
MODE=${1:-build}
HELPER="$ROOT/tools/cloud-native.py"
fail() { printf 'cloud-native: %s\n' "$*" >&2; exit 1; }
case "$MODE" in
    --help)
        echo 'Usage: bash scripts/cloud-native.sh [--plan|--fetch|--check|--publish|build]'
        echo 'Default: build under CLOUD_NATIVE_BUILD (default build/cloud-native).'
        echo '--publish also copies products into deps/ of the coordinator isolated WORK only.'
        exit 0 ;;
    --plan) exec python3 "$HELPER" plan ;;
    --fetch) exec python3 "$HELPER" fetch --cache "$CACHE" ;;
    --check|--publish|build) ;;
    *) fail "Unknown argument: $MODE" ;;
esac
[[ $(uname -s) == Darwin ]] || fail 'Actual macOS and Xcode required; Linux is not an Apple build acceptance host.'
for tool in python3 xcrun xcodebuild xcode-select curl tar make rsync meson ninja go pkg-config brew; do
    command -v "$tool" >/dev/null || fail "Missing tool: $tool (install in workflow setup; this script never installs tools)"
done
python3 -c 'import sys; sys.version_info >= (3, 12) or sys.exit("Python >=3.12 is required for safe tar extraction")'
# clang in iSH Meson must be Apple clang, while the guest VDSO needs Homebrew LLVM.
DEVELOPER_PATH=$(xcode-select -p)
export PATH="$DEVELOPER_PATH/Toolchains/XcodeDefault.xctoolchain/usr/bin:$PATH"
LLVM_PREFIX=$(brew --prefix llvm)
ARCHIVE_PREFIX=$(brew --prefix libarchive)
[[ -x "$LLVM_PREFIX/bin/clang" ]] || fail 'Homebrew LLVM clang is missing'
# lld is a separate Homebrew formula on current macOS runners.
if [[ -x "$LLVM_PREFIX/bin/ld.lld" ]]; then
    export PATH="$PATH:$LLVM_PREFIX/bin"
else
    LLD_PREFIX=$(brew --prefix lld 2>/dev/null) || fail 'Missing ELF linker: add brew install lld to workflow setup'
    [[ -x "$LLD_PREFIX/bin/ld.lld" ]] || fail 'Missing ld.lld: add brew install lld'
    export PATH="$PATH:$LLD_PREFIX/bin:$LLVM_PREFIX/bin"
fi
export PKG_CONFIG_PATH="$ARCHIVE_PREFIX/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
# Do not inherit mobile SDK/CFLAGS into host-native tools or configure probes.
unset SDKROOT CFLAGS CXXFLAGS LDFLAGS CPATH LIBRARY_PATH
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-path
SDK_VERSION=$(xcrun --sdk iphoneos --show-sdk-version)
python3 - "$SDK_VERSION" <<'PY'
import sys
v=tuple(map(int,sys.argv[1].split('.')[:2]))
if v < (26,2): raise SystemExit('iPhoneOS SDK >=26.2 required by Minis project')
PY
# Rclone builds both arm64 slices even for a device-only app build.
xcrun --sdk iphonesimulator --show-sdk-path >/dev/null
xcrun --sdk iphoneos metal --version
pkg-config --exists libarchive || fail 'Host libarchive pkg-config metadata missing'
export GOTOOLCHAIN=${GOTOOLCHAIN:-go1.25.5}
export GOEXPERIMENT=${GOEXPERIMENT:-nojsonv2}
[[ "$GOTOOLCHAIN" == go1.25.5 && "$GOEXPERIMENT" == nojsonv2 ]] || fail 'Validated native build requires Go 1.25.5 and GOEXPERIMENT=nojsonv2'
[[ $(go env GOVERSION) == go1.25.5 ]] || fail 'Go toolchain must resolve to go1.25.5'
go version
# Keep CLI and workflow builds on the same run #9 module/toolchain contract.
python3 "$HELPER" resources
[[ "$MODE" != --check ]] || { echo 'Native preflight passed; no native compilation attempted.'; exit 0; }
[[ ! -e "$WORK" ]] || fail "Generated work directory exists: $WORK; choose fresh CLOUD_NATIVE_BUILD"
mkdir -p "$BUILD"
python3 "$HELPER" fetch --cache "$CACHE"
python3 "$HELPER" stage --work "$WORK" --cache "$CACHE"
# Pre-download and verify Go modules before the expensive C/FFmpeg builds.
export GOFLAGS="${GOFLAGS:-} -mod=readonly"
(
    cd "$WORK/deps/rclone-mobile"
    go mod download
    go mod verify
)
# Probe an actual Linux ELF link. Apple clang/ld cannot produce the guest VDSO.
printf 'void cloud_vdso_probe(void) {}\n' > "$BUILD/vdso-probe.c"
"$LLVM_PREFIX/bin/clang" -target aarch64-linux-gnu -fuse-ld=lld -nostdlib -shared -fPIC \
    "$BUILD/vdso-probe.c" -o "$BUILD/vdso-probe.so"
(
    cd "$WORK"
    bash deps/build_lame.sh
    [[ -s deps/lame-build/lib/libmp3lame.a ]] || fail 'LAME missing before FFmpeg'
    bash deps/build_ffmpeg.sh
    bash deps/build_ish.sh
    # build_ish calls build_aot; missing assembly produces its documented stub.
    # Missing chain or failed output must never be silently skipped.
    [[ -s deps/libs/libish_aot.a ]] || fail 'AOT archive missing after build_ish'
    bash deps/build_rclone_ios.sh
)
python3 "$HELPER" verify --work "$WORK"
# Default direct invocation leaves the submitted source pristine. The parent
# cloud coordinator has an already isolated copy at this exact location.
PUBLISH=0
if [[ -n ${CLOUD_OUTPUT:-} ]]; then
    EXPECTED=$(python3 -c 'import pathlib,sys; print((pathlib.Path(sys.argv[1])/"work/source").resolve())' "$CLOUD_OUTPUT")
    [[ "$ROOT" != "$EXPECTED" ]] || PUBLISH=1
fi
if [[ "$MODE" == --publish && "$PUBLISH" != 1 ]]; then
    fail '--publish requires ROOT == CLOUD_OUTPUT/work/source, an isolated coordinator checkout'
fi
if [[ "$PUBLISH" == 1 ]]; then
    for product in libs include frameworks resources; do
        mkdir -p "$ROOT/deps/$product"
        rsync -a "$WORK/deps/$product/" "$ROOT/deps/$product/"
    done
    mkdir -p "$CLOUD_OUTPUT/evidence"
    cp "$WORK/native-inputs.json" "$CLOUD_OUTPUT/evidence/native-inputs.json"
fi
printf 'Native outputs: %s/deps (published to isolated checkout: %s)\n' "$WORK" "$PUBLISH"
