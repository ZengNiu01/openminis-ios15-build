#!/usr/bin/env bash
# Cloud-only build coordinator. Never installs to a device or publishes releases.
set -euo pipefail
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
cd "$ROOT"
# Refuse before bash process-substitution logging (not supported by all Linux
# /dev/fd layouts). Only real macOS proceeds to the Xcode coordinator.
if [[ $(uname -s) != Darwin ]]; then
    echo 'Cloud build requires an actual macOS runner with Xcode.' >&2
    exit 69
fi
OUT="$ROOT/cloud-output"
mkdir -p "$OUT/logs" "$OUT/evidence" "$OUT/packages"
export CLOUD_OUTPUT="$OUT"
exec > >(tee -a "$OUT/logs/coordinator.log") 2>&1
PHASE=preflight
START=$SECONDS
TIMES="$OUT/evidence/build-times.tsv"
CACHE_LOG="$OUT/evidence/cache-use.tsv"
printf 'stage\tseconds\texit\n' > "$TIMES"
printf 'layer\tobservation\n' > "$CACHE_LOG"
phase() {
    local elapsed=$((SECONDS - START))
    printf '%s\t%s\t%s\n' "$PHASE" "$elapsed" "${2:-0}" >> "$TIMES"
    echo "stage: $PHASE ${elapsed}s (exit ${2:-0})"
    PHASE=$1
    START=$SECONDS
}
cache_note() {
    printf '%s\t%s\n' "$1" "$2" >> "$CACHE_LOG"
    echo "cache: $1 $2"
}
finish() {
    local code=$?
    set +e
    phase done "$code"
    printf 'cloud-build exit: %s\n' "$code"
}
trap finish EXIT
export CLOUD_MINIMUM_IOS="${CLOUD_MINIMUM_IOS:-15.0}"
export IPHONEOS_DEPLOYMENT_TARGET="$CLOUD_MINIMUM_IOS"
xcodebuild -version | tee "$OUT/evidence/xcode.txt"
xcrun --sdk iphoneos --show-sdk-version | tee "$OUT/evidence/sdk-version.txt"
xcrun swiftc --version | tee "$OUT/evidence/swift-version.txt"
for source in src/ios/Minis.xcodeproj/project.pbxproj DevKit/Apelin/Apelin.xcodeproj/project.pbxproj scripts/cloud-prepare.py scripts/cloud-cache.py scripts/cloud-native.sh scripts/cloud-package.py scripts/cloud-thin.py tools/build-identity.py; do
    [[ -f "$source" ]] || { echo "Missing complete cloud source input: $source" >&2; exit 66; }
done
python3 tools/cloud-source-evidence.py --output "$OUT/evidence/source-checkout.json"
python3 tools/build-identity.py --runtime-audit --output "$OUT/evidence/build-identity.json"
python3 - <<'PY'
import re,subprocess
text=subprocess.check_output(['xcrun','swiftc','--version'],text=True)
m=re.search(r'Swift version (\d+)\.(\d+)',text)
if not m or tuple(map(int,m.groups())) < (6,1):
    raise SystemExit('Xcode must provide Swift >=6.1 for preserved Agent dependencies; select a newer installed Xcode.')
PY
if [[ ${1:-} == --check ]]; then
    echo 'Runner and source entry checks passed. No compilation attempted.'
    exit 0
fi
# Work caches live under cloud-output/work and are intentionally reused across
# builds: native dependencies, SwiftPM checkouts, DerivedData and Swift runtime
# are expensive to recreate and valid as long as their input stamps match.
phase prepare
WORKROOT="$OUT/work"
VAD_CACHE="$WORKROOT/vad-cache"
mkdir -p "$VAD_CACHE/inputs"
# Every packaging run needs fresh result bundles and an empty output directory.
/bin/rm -f "$OUT/packages"/*.deb "$OUT/packages"/SHA256SUMS "$OUT/packages"/cloud-package-report.json 2>/dev/null || true
/bin/rm -rf "$OUT/evidence/Minis.xcresult"
# All generated manifests, source setup and vendor build mutations stay in an
# isolated checkout copy; preserve the submitted source as the reviewable input.
mkdir -p "$WORKROOT/source"
rsync -a --exclude .git --exclude cloud-output ./ "$WORKROOT/source/"
WORK="$WORKROOT/source"
python3 scripts/cloud-prepare.py --help > "$OUT/evidence/cloud-prepare-help.txt"
python3 scripts/cloud-prepare.py --root "$WORK" --output "$OUT/evidence/prepare-report.json"
phase native
NATIVE_STAMP=${CI_NATIVE_KEY:-$(python3 scripts/cloud-cache.py native)}
NATIVE_REASON=$(python3 scripts/cloud-cache.py check "$NATIVE_STAMP")
if [[ "$NATIVE_REASON" == verified ]]; then
    cache_note native 'reused: input stamp and complete product digests verified'
else
    cache_note native "rebuilding: $NATIVE_REASON"
    # Discard only generated products in the isolated tree, never source resources.
    /bin/rm -rf "$WORK/build/cloud-native" "$WORK/deps/"{libs,include,frameworks} \
        "$WORK/deps/resources/libvdso.so.elf" "$WORKROOT/native-manifest.json"
    (
        cd "$WORK"
        bash scripts/cloud-native.sh
    ) 2>&1 | tee "$OUT/logs/native-build.log"
    python3 scripts/cloud-cache.py seal "$NATIVE_STAMP"
    cache_note native 'rebuilt and sealed'
fi
DERIVED_APP="$WORKROOT/app-derived"
DERIVED_ENGINE="$WORKROOT/engine-derived"
COMMON=(MARKETING_VERSION="${CLOUD_PACKAGE_VERSION:-1.15.62}" -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO 'CODE_SIGN_IDENTITY=' DEVELOPMENT_TEAM= ENABLE_USER_SCRIPT_SANDBOXING=NO COMPILATION_CACHE_ENABLE_CACHING=YES)
# The submitted source snapshot has no app Package.resolved (it is excluded by
# the source .gitignore), so resolve once WITHOUT the strict lock flag to let
# Xcode produce the genuine lockfile, then keep every later step pinned to it.
phase swiftpm-app
python3 scripts/cloud-cache.py before app
APP_LOCK="$WORK/src/ios/Minis.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
if [[ ! -f "$APP_LOCK" ]]; then
    cache_note swiftpm-app 'no prepared lock: initial Xcode resolution required'
    echo "No app Package.resolved in the submitted source; producing one with the resolver."
    xcodebuild -resolvePackageDependencies -project "$WORK/src/ios/Minis.xcodeproj" -scheme Minis -clonedSourcePackagesDirPath "$WORKROOT/app-packages" 2>&1 | tee "$OUT/logs/app-resolve-initial.log"
fi
# Resolve separately and keep the genuine resolver-produced lockfiles as build
# evidence. Do not call a manually authored candidate lock a resolved lock.
xcodebuild -resolvePackageDependencies -project "$WORK/src/ios/Minis.xcodeproj" -scheme Minis -clonedSourcePackagesDirPath "$WORKROOT/app-packages" -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates 2>&1 | tee "$OUT/logs/app-resolve.log"
cache_note swiftpm-app "$(python3 scripts/cloud-cache.py after app)"
# Same self-heal for the engine project: the prepared work tree may not carry
# its Package.resolved, and the strict flag would refuse to start.
phase swiftpm-engine
python3 scripts/cloud-cache.py before engine
ENGINE_LOCK="$WORK/DevKit/Apelin/Apelin.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
if [[ ! -f "$ENGINE_LOCK" ]]; then
    cache_note swiftpm-engine 'no prepared lock: initial Xcode resolution required'
    echo "No engine Package.resolved in the prepared source; producing one with the resolver."
    xcodebuild -resolvePackageDependencies -project "$WORK/DevKit/Apelin/Apelin.xcodeproj" -scheme MinisDevKitEngine -clonedSourcePackagesDirPath "$WORKROOT/engine-packages" 2>&1 | tee "$OUT/logs/engine-resolve-initial.log"
fi
xcodebuild -resolvePackageDependencies -project "$WORK/DevKit/Apelin/Apelin.xcodeproj" -scheme MinisDevKitEngine -clonedSourcePackagesDirPath "$WORKROOT/engine-packages" -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates 2>&1 | tee "$OUT/logs/engine-resolve.log"
cache_note swiftpm-engine "$(python3 scripts/cloud-cache.py after engine)"
phase app-compile
set +e
xcodebuild -showBuildTimingSummary COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES -project "$WORK/src/ios/Minis.xcodeproj" -scheme Minis -derivedDataPath "$DERIVED_APP" -clonedSourcePackagesDirPath "$WORKROOT/app-packages" -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates -resultBundlePath "$OUT/evidence/Minis.xcresult" "${COMMON[@]}" build 2>&1 | tee "$OUT/logs/app-build.log"
APP_BUILD_STATUS=${PIPESTATUS[0]}
set -e
cache_note app "$(python3 scripts/cloud-cache.py stats)"
if [[ $APP_BUILD_STATUS -ne 0 ]]; then
    echo "=== app build errors (last 40) ==="
    grep -n 'error:' "$OUT/logs/app-build.log" | tail -40 || echo "(no error: lines in app-build.log)"
    exit "$APP_BUILD_STATUS"
fi
# Print the compilation cache size: this is the only in-build evidence of
# whether Codemagic will have anything to save. The cache follows
# -derivedDataPath, so it must sit under our own DerivedData, and the flag only
# takes effect on Xcode 26+.
if [ -d "$DERIVED_APP/CompilationCache.noindex" ]; then
    echo "compilation cache: $(du -sh "$DERIVED_APP/CompilationCache.noindex" 2>/dev/null | cut -f1) at $DERIVED_APP/CompilationCache.noindex"
else
    echo "compilation cache: absent under $DERIVED_APP (nothing to save)"
fi
# Rebuild the VAD device slice from pinned source for iOS 15.0, or reuse the
# audited result when the pinned inputs and compiler have not changed.
phase vad
VAD_STAMP=$(python3 - <<'PY'
import hashlib, subprocess
from pathlib import Path
root = Path.cwd()
h = hashlib.sha256()
h.update((root / 'tools/rebuild-vad-ios15.py').read_bytes())
h.update(subprocess.check_output(['xcrun','--sdk','iphoneos','clang++','--version']))
for digest in ('acdb1151ed10fe53fc23741c45ad9fc21e7ac4e4e76423d7544463b9a2152fe1',
               '3ee3d36e9207a09fa3133c405f08a49a0d023f173ee5b4a47c047362aba56856',
               '498ba860229e0ce45e6983ce44478a836b0c0763451ed37a8b1f8e74a8a0dc1f'):
    h.update(digest.encode())
print(h.hexdigest())
PY
)
if [[ -f "$VAD_CACHE/stamp" ]] && [[ "$(cat "$VAD_CACHE/stamp")" == "$VAD_STAMP" ]] \
   && [[ -s "$VAD_CACHE/RealTimeCutVADCXXLibrary" ]] && [[ -s "$VAD_CACHE/Info.plist" ]] && [[ -s "$VAD_CACHE/vad-ios15-rebuild.json" ]]; then
    python3 - "$OUT" "$VAD_CACHE" <<'PY' > "$OUT/logs/vad-rebuild.log" 2>&1
from pathlib import Path
import json, shutil, sys
out, cache = map(Path, sys.argv[1:])
products = out / 'work/app-derived/Build/Products/Release-iphoneos'
artifacts = [p for p in products.rglob('RealTimeCutVADCXXLibrary.framework')
             if p.parent.name == 'Frameworks' and p.parent.parent.suffix == '.app']
assert len(artifacts) == 1, 'Expected exactly one built app VAD framework'
artifact = artifacts[0]
shutil.copyfile(cache / 'RealTimeCutVADCXXLibrary', artifact / 'RealTimeCutVADCXXLibrary')
shutil.copyfile(cache / 'Info.plist', artifact / 'Info.plist')
signature = artifact / '_CodeSignature'
if signature.exists():
    shutil.rmtree(signature)
(out / 'evidence/vad-ios15-rebuild.json').write_text(
    json.dumps(json.loads((cache / 'vad-ios15-rebuild.json').read_text()), indent=2) + '\n')
print('Reused audited VAD iOS 15.0 rebuild; pinned inputs and compiler unchanged.')
PY
    cache_note vad 'reused: stamp matched and audited files copied'
else
    cache_note vad 'rebuilding: stamp changed or audited files missing'
    /bin/rm -rf "$ROOT/cloud-output/vad-ios15"
    python3 "$ROOT/tools/rebuild-vad-ios15.py" --root "$ROOT" --cache "$VAD_CACHE/inputs" > "$OUT/logs/vad-rebuild.log" 2>&1
    python3 - "$OUT" "$VAD_CACHE" "$ROOT" <<'PY'
from pathlib import Path
import shutil, sys
out, cache, root = map(Path, sys.argv[1:])
products = out / 'work/app-derived/Build/Products/Release-iphoneos'
artifacts = [p for p in products.rglob('RealTimeCutVADCXXLibrary.framework')
             if p.parent.name == 'Frameworks' and p.parent.parent.suffix == '.app']
assert len(artifacts) == 1, 'Expected exactly one rebuilt app VAD framework'
artifact = artifacts[0]
shutil.copyfile(artifact / 'RealTimeCutVADCXXLibrary', cache / 'RealTimeCutVADCXXLibrary')
shutil.copyfile(artifact / 'Info.plist', cache / 'Info.plist')
shutil.copyfile(out / 'evidence/vad-ios15-rebuild.json', cache / 'vad-ios15-rebuild.json')
for name in ('source.tar.gz','webrtc.xcframework.zip','onnx-1.20.0.zip'):
    src = root / 'cloud-output/vad-ios15' / name
    if src.is_file():
        shutil.copyfile(src, cache / 'inputs' / name)
PY
    printf '%s\n' "$VAD_STAMP" > "$VAD_CACHE/stamp"
fi
phase engine
ENGINE_STAMP=$(python3 scripts/cloud-cache.py engine)
# Engine products travel as a stamp-named tarball inside the cached directory, so
# a build whose Apelin inputs did not change skips compile AND link entirely.
# Archive layout is relative to cloud-output/: work/engine-derived,
# work/engine-stamp, evidence/Engine.xcresult. The xcresult must travel because
# cloud-package.py resolves it strictly.
ENGINE_CACHE="$ROOT/${MINIS_ENGINE_CACHE:-cloud-output/engine-cache}"
ENGINE_TARBALL="$ENGINE_CACHE/engine-$ENGINE_STAMP.tar.gz"
mkdir -p "$ENGINE_CACHE"
build_engine() {
    /bin/rm -rf "$DERIVED_ENGINE" "$OUT/evidence/Engine.xcresult"
    mkdir -p "$DERIVED_ENGINE/Build" "$OUT/evidence"
    xcodebuild -project "$WORK/DevKit/Apelin/Apelin.xcodeproj" -scheme MinisDevKitEngine \
        -derivedDataPath "$DERIVED_ENGINE" -clonedSourcePackagesDirPath "$WORKROOT/engine-packages" \
        -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates \
        -resultBundlePath "$OUT/evidence/Engine.xcresult" "${COMMON[@]}" build 2>&1 | tee "$OUT/logs/engine-build.log"
    printf '%s\n' "$ENGINE_STAMP" > "$WORKROOT/engine-stamp"
    # [T-engine-cache-size] 只打包 Products，不打包 Build 中间产物：缓存命中的
    # 判定只看 stamp + Products 目录，而 .o/.swiftmodule/CompilationCache 加起来
    # 是几百 MB 到 1 GB 的死重量，压进 3GB 额度里会把 app 那份挤掉。
    tar -czf "$ENGINE_TARBALL" -C "$OUT" \
        work/engine-derived/Build/Products \
        work/engine-stamp \
        evidence/Engine.xcresult
    cache_note engine 'rebuilt and archived'
    echo "Cached engine products as $(basename "$ENGINE_TARBALL")"
}
if [[ -f "$WORKROOT/engine-stamp" ]] && [[ "$(cat "$WORKROOT/engine-stamp")" == "$ENGINE_STAMP" ]] \
   && [[ -d "$DERIVED_ENGINE/Build/Products/Release-iphoneos" ]] && [[ -d "$OUT/evidence/Engine.xcresult" ]]; then
    cache_note engine "reused local products: matching stamp"
    echo "Reusing verified engine build (stamp $ENGINE_STAMP)"
elif [[ -f "$ENGINE_TARBALL" ]]; then
    echo "Restoring engine products from cache (stamp $ENGINE_STAMP)"
    /bin/rm -rf "$DERIVED_ENGINE" "$OUT/evidence/Engine.xcresult"
    mkdir -p "$OUT/evidence"
    if tar -xzf "$ENGINE_TARBALL" -C "$OUT" && [[ -f "$WORKROOT/engine-stamp" ]] \
       && [[ "$(cat "$WORKROOT/engine-stamp")" == "$ENGINE_STAMP" ]] && [[ -d "$DERIVED_ENGINE/Build/Products/Release-iphoneos" ]] \
       && [[ -d "$OUT/evidence/Engine.xcresult" ]]; then
        cache_note engine 'reused: archive, stamp, products and result bundle present'
        echo "Engine cache restored intact"
    else
        cache_note engine 'rebuilding: unusable archive or mismatched stamp'
        echo "Engine cache unusable; rebuilding." >&2
        /bin/rm -f "$ENGINE_TARBALL" "$WORKROOT/engine-stamp"
        build_engine
    fi
else
    cache_note engine 'rebuilding: no archive for current source and compiler'
    build_engine
fi
# Thinning invalidates signatures, so it precedes ALL staging/ldid signing.
# Keep the Xcode toolchain input unchanged; only prepare an isolated arm64 copy.
phase runtime
RUNTIME_DIR="$WORKROOT/swift-runtime-arm64"
if [[ -d "$RUNTIME_DIR" ]] && [[ -n "$(find "$RUNTIME_DIR" -mindepth 1 -print -quit)" ]]; then
    cache_note runtime "reused prepared runtime"
    echo "Reusing prepared Swift runtime at $RUNTIME_DIR"
else
    cache_note runtime "preparing: no runtime present"
    python3 scripts/cloud-thin.py --prepare-swift-runtime "$RUNTIME_DIR" 2>&1 | tee "$OUT/logs/swift-runtime.log"
fi
phase thin
python3 scripts/cloud-thin.py "$DERIVED_APP/Build/Products/Release-iphoneos" "$DERIVED_ENGINE/Build/Products/Release-iphoneos" 2>&1 | tee "$OUT/logs/cloud-thin.log"
phase package
python3 scripts/cloud-package.py --help > "$OUT/evidence/cloud-package-help.txt"
python3 scripts/cloud-package.py --app-products "$DERIVED_APP/Build/Products/Release-iphoneos" --engine-products "$DERIVED_ENGINE/Build/Products/Release-iphoneos" --app-xcresult "$OUT/evidence/Minis.xcresult" --engine-xcresult "$OUT/evidence/Engine.xcresult" --output "$OUT/packages" --bootstrap "${CLOUD_BOOTSTRAP:-roothide}" --version "${CLOUD_PACKAGE_VERSION:-1.15.62}" --swift-runtime-dir "$RUNTIME_DIR"
# The entitlement switcher ships as its own small package. It stays out of
# cloud-package.py because that packager validates the main app's exact
# structure, and it must keep working when the Minis app itself will not launch.
# A failure here must not cost the main DEB: it is an add-on, so it is logged
# and skipped rather than aborting the publish.
# Off by default. The helper package changes far less often than the app, and
# a main build should not spend time repacking something that is byte-identical
# to the last release. Set CLOUD_BUILD_MINISENT=1 to include it.
phase extras
if [ "${CLOUD_BUILD_MINISENT:-0}" = "1" ]; then
    bash scripts/build-minisent.sh 2>&1 | tee "$OUT/logs/minisent-build.log" \
        || echo 'warning: minisent package failed; the main DEB is still published' >&2
else
    echo "minisent package skipped (set CLOUD_BUILD_MINISENT=1 to include it)"
fi
phase evidence
python3 - "$WORK" "$OUT" <<'PY'
from pathlib import Path
import hashlib,json,shutil,sys
root,out=map(Path,sys.argv[1:]);rows=[]
for path in root.rglob('Package.resolved'):
    if any(x in path.parts for x in ('.build','checkouts','artifacts')): continue
    rel=path.relative_to(root);dest=out/'evidence/resolved-locks'/rel
    dest.parent.mkdir(parents=True,exist_ok=True);shutil.copyfile(path,dest)
    rows.append({'path':str(rel),'sha256':hashlib.sha256(path.read_bytes()).hexdigest()})
(out/'evidence/resolver-locks.json').write_text(json.dumps(rows,indent=2)+'\n')
PY
(cd "$OUT/packages" && shasum -a 256 ./*.deb > SHA256SUMS)
echo 'Cloud compilation/packaging commands completed. Installation and device runtime remain unverified.'
