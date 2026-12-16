# Minis FFmpeg 6.1.2 device-native framework builder

`deps/apelin-ffmpeg.py` implements an actual native configure/make/fftools/link/package pipeline. It is separate from `deps/apelin-native.py`; that older adapter's `ffmpeg` stage deliberately remains blocked. Invoke this driver explicitly after building LAME.

## Status and scope

Implemented source-side build pipeline, **not yet executed against the full FFmpeg release on an iOS device**. No source archive, compiler SDK or binary framework is supplied/downloaded by this driver. No complete Minis build, runtime FFmpeg invocation, signing, package creation or installation is claimed.

Portable tests pass, including compilation and linking of a real thin arm64 iOS Mach-O dylib using the available LLVM tools. That fixture uses no SDK dependencies; it is not a full FFmpeg build or device execution test.

## Prerequisites

Run the build under a native **Darwin arm64** Python 3.9+ runtime on the device, such as Apelin's native execution environment. The emulated Alpine shell is Linux and is explicitly refused. Supply:

- Complete compatible iPhoneOS **device** SDK in SDKROOT.
- Native clang and an iPhoneOS-capable Mach-O linker, ar, ranlib, nm, strip.
- Native `install_name_tool` or `llvm-install-name-tool` supporting `-id` and `-change`.
- Native sh, make, patch and Python tarfile support for your selected source archive compression (for `.tar.xz`, Python's lzma module).
- LAME built for arm64 iOS using the native adapter, including `deps/lame-build/lib/libmp3lame.a` and `include/lame/lame.h`. This driver requires LAME; it does not silently omit MP3 support.
- A pristine local official **FFmpeg 6.1.2** source tar archive and an independently obtained trusted SHA-256.

The existing LAME archive is validated using `deps/apelin-native.py`: empty archives, Linux ELF, simulator and wrong-platform Mach-O members are rejected. Do not replace it with a bootstrap dynamically linked LAME library.

## Tool configuration

```sh
export SDKROOT=/absolute/path/to/iPhoneOS.sdk
export CC=/absolute/path/to/native/clang
export AR=/absolute/path/to/native/llvm-ar
export RANLIB=/absolute/path/to/native/llvm-ranlib
export NM=/absolute/path/to/native/llvm-nm
export STRIP=/absolute/path/to/native/llvm-strip
export INSTALL_NAME_TOOL=/absolute/path/to/native/llvm-install-name-tool
```

Tool variables are parsed as quoted argument arrays, not evaluated as shell commands. The configure script itself is the reviewed archive's local source script, executed through native sh. No remote scripts are fetched or run.

## Planning

```sh
python3 deps/apelin-ffmpeg.py --plan
```

Prints configure arguments, fourteen fftools sources plus redirection implementation, seven output frameworks, the required exported ABI and explicit disabled-Metal policy. It does not run tool discovery or build anything. JSON contains `buildPerformed:false` and `buildSucceeded:false`; exit zero means a plan was printed, not that any dependency compiled.

## Actual build

First build LAME using the earlier adapter:

```sh
python3 deps/apelin-native.py --build --stage lame --jobs 2
```

Then run:

```sh
python3 deps/apelin-ffmpeg.py --build \
  --source /absolute/path/ffmpeg-6.1.2.tar.xz \
  --sha256 ACTUAL_INDEPENDENTLY_VERIFIED_64_HEX_DIGEST \
  --min-ios 16.0 --jobs 2
```

`--lame-prefix /absolute/path/to/device-lame-install` selects another validated static LAME installation. `--repo` and `--sdkroot` are optional overrides. Parallelism defaults to two and is bounded to 1–16.

There is intentionally **no invented default SHA-256**, directory-source shortcut, moving Git branch or automatic download. The supplied archive must hash correctly, contain the `ffmpeg-6.1.2/` root and `RELEASE` value 6.1.2. Extraction rejects traversal, absolute names, symlinks, hardlinks, device nodes, duplicate files, excessive member counts and excessive expanded size. The build occurs only in the disposable verified copy under `deps/.apelin-ffmpeg/`.

## Pipeline details

1. Refuse non-native/non-arm64 execution, incomplete SDK, missing tools, missing source arguments, modified local patch inputs or invalid LAME archive.
2. Compile and link a real iPhoneOS C probe containing TargetConditionals checks. It is not signed, installed or executed by this adapter.
3. Verify and extract the supplied source archive.
4. Apply the exact pinned `0001-ffmpeg-reset-statics.patch` using a successful dry-run before actual application.
5. Rename exactly one `int main(int argc, char **argv)` to `ffmpeg_main` and require the reset-statics definition.
6. Copy the hash-pinned thread-local stdout/stderr redirect implementation/header into fftools.
7. Configure shared iOS arm64 libraries, make and install into temporary staging.
8. Compile all original Minis fftools source units independently with the forced redirect header, except the redirect implementation itself, which must not receive its own macros. Archive the resulting real Mach-O objects and validate them.
9. Package six component frameworks, rewrite each install ID and inter-library reference, and copy installed headers/plists.
10. Link FFmpeg.framework using `-force_load libfftools.a` plus reexports of all six rewritten component dylibs and the original Apple/system frameworks/libraries.
11. Copy the complete libav*/sw* API header trees into the umbrella; emit `FFmpeg.h`, modulemap and concrete framework plist.
12. Parse all framework Mach-O load commands, require arm64 iOS dylibs and correct @rpath identities, reject unexpected non-system load paths, and check every symbol used directly by Minis's FFmpegOffload.
13. Only then publish the seven frameworks and a JSON source/patch/binary hash receipt.

## Deliberate configuration choices

The effective configure options track the original Minis script:

- Darwin/arm64/iPhoneOS target and SDK.
- Shared libraries; no FFmpeg standalone programs, docs, debugging, avdevice or postproc.
- VideoToolbox, H.264/HEVC hardware acceleration, AudioToolbox, LAME MP3 encoder.
- Network and SecureTransport.
- Protocol allowlist: file, pipe, HTTP, HTTPS, HLS, TCP, TLS; HLS demuxer.
- `scale_vt` disabled as upstream.
- **GPL and nonfree explicitly disabled.**

Additional fail-closed choices:

- Automatic third-party dependency detection is disabled. Unexpected bootstrap libraries must not silently become runtime dependencies.
- **Metal is explicitly disabled.** No Apple Metal compiler/metallib availability is inferred. This is a disclosed filter-capability reduction versus an upstream build with its Metal toolchain. VideoToolbox remains enabled. No claim is made that the optional Metal-backed deinterlacing filter is present.
- No deprecated embedded-bitcode flag is required for this jailbreak/device build.

After configure, the generated config must confirm GPL/nonfree off and LAME/VideoToolbox/SecureTransport on. The build stops otherwise.

## Exact offload ABI

The umbrella exports `ffmpeg_main`, `ffmpeg_reset_statics`, thread-local `noff_stdout_fd` / `noff_stderr_fd`, av_log redirection helpers, and the fftools global variables referenced by `src/ios/NativeOffloads/FFmpegOffload.m`. The driver checks this list with native nm before publication; an ordinary FFmpeg library is not accepted merely because libavcodec links.

The original Minis build does **not** expose an in-process `ffprobe_main`; neither does this driver. `--disable-programs` is intentional: the fourteen fftools sources are compiled separately into the embedded library. A future ffprobe feature needs a separate ABI/state/reset design; it must not be advertised as implemented here.

The umbrella's public header wraps entry declarations in `extern "C"` for ObjC++/C++ use. Header trees remain available under `FFmpeg.framework/Headers/libav*` and `libsw*`, matching the app's existing header-search convention.

## Framework outputs

Published below `deps/frameworks/`:

```
FFmpeg.framework
libavcodec.framework
libavformat.framework
libavutil.framework
libavfilter.framework
libswresample.framework
libswscale.framework
ffmpeg-native-build.json
```

Each executable's install name is:

```
@rpath/<name>.framework/<name>
```

All six inter-library dependencies are rewritten to framework names. Framework headers, concrete Info.plist values, source license texts when present, and the umbrella modulemap are included. The receipt records source hash, fixed patch hashes, executable hashes, platform/minimum OS, Metal disabled, LAME enabled and **signed:false**.

**Frameworks are intentionally unsigned.** Native code-signing and embedding are the app/package driver's responsibility. No codesign/ldid is invoked. Signing failures are not worked around, and this script does not install the resulting dylibs.

## Failure semantics

- Exit 0 for a printed plan or a fully validated selected FFmpeg dependency build.
- Exit 2 for invalid arguments, wrong host, missing prerequisites, hash mismatch, configure/compiler/linker failure, bad Mach-O paths/platforms or missing symbols.
- Before successful validation, no frameworks are published from this invocation.
- Replacement of all seven published directories is not globally transactional. A filesystem failure during publication may leave a partial replacement; the current exit status is authoritative. Never treat an older receipt as success for a later failed run.
- There is no full-app or runtime success field. A successful dependency build explicitly excludes those claims.

## Tests

```sh
PYTHONDONTWRITEBYTECODE=1 python3 tools/ffmpeg-tests/test_apelin_ffmpeg.py
```

Ten tests pass: plan truthfulness, LGPL/Metal/protocol build contract, archive hash extraction, traversal/link rejection, local patch hashes, framework platform/install-ID parser, native-host fail-closed behavior, invalid arguments, output symlink rejection, and an **actual arm64 iOS Mach-O dylib compile/link fixture** when clang/ld64.lld are available. Fixture and parser tests do not establish that full FFmpeg builds or runs on an iPhone.

Required target-device acceptance remains: build from the trusted full release, inspect all output dependencies/exports, sign/embed through the main driver, and run at least two sequential offloaded FFmpeg operations to exercise reset state and independent stdout/stderr redirection. Confirm MP3 output and VideoToolbox functionality separately; do not infer them from compilation alone.
