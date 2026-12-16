# Device-native dependency adapter (Apelin / jailbreak)

`deps/apelin-native.py` is an executable **dependency build driver**, not an Xcode wrapper, a complete Minis app builder, a downloader, a signer, or an installer. It never calls `git`, `xcrun` or `xcodebuild`. It builds in disposable staging directories and does not patch the restored iSH/LAME source trees in place.

## Implemented versus explicitly blocked

| Stage | Actual implementation | Published outputs |
|---|---|---|
| `ish` | Meson/Ninja Darwin arm64 iPhoneOS build of the original iSH fork; separately compiled/linked Linux ELF VDSO; compiled AOJIT stub archive | `deps/libs/{libish,libish_emu,libfakefs,libish_aot}.a`, `deps/include/ish/`, `deps/resources/{libvdso.so.elf,RootfsPatch.bundle}` |
| `lame` | Device-native configure/make/static-library build from vendored LAME 3.100, in a separate source copy | `deps/lame-build/lib/libmp3lame.a`, API headers and other install files |
| `rootfs` | Build the fork's real native `fakefsify` against device libarchive; convert a local hash-verified Alpine AArch64 archive; validate SQLite and write the expected ZIP layout | `deps/resources/alpine-rootfs.zip` |
| `ffmpeg` | **NOT IMPLEMENTED.** Both plan and build state this explicitly; selecting it in a build fails before starting any stage | None |

The missing FFmpeg port is not substituted with system `ffmpeg`, Alpine ELF libav libraries or a fabricated framework. Building a subset of dependencies is not evidence that the full application builds. rclone/Go, Swift packages, app/extension compilation, resource compilation, signing and Debian packaging are outside this adapter.

**Execution status:** portable tests pass, including an actual AArch64 Linux VDSO compile and ELF link on the available Linux toolchain. Darwin/iOS iSH, LAME and fakefsify execution has **not** been run in this environment. Treat these as implemented native command paths requiring target-device validation, not proven working device artifacts.

## Host requirements

Run `--build` in a **native Darwin arm64 environment on the device**, for example Apelin's native execution worker. Running Python inside Minis's emulated Alpine shell has `sys.platform == linux` and is deliberately rejected. The native runtime must have:

- Python **3.9+**, including `sqlite3`, `tarfile` and `zipfile`.
- An executable arm64 Darwin `clang` and Mach-O linker able to target `arm64-apple-ios16.0` (or your selected minimum).
- A complete, compatible **iPhoneOS device SDK** in `SDKROOT`; simulator SDKs are rejected.
- Native `ar`, `ranlib`, `strip`, `sh`, `cp`, Meson, Ninja and make as appropriate.
- For VDSO: clang with an AArch64 ELF backend plus **ELF `ld.lld`**, separate from Apple's Mach-O linker. Apple `ld` is not an ELF linker.
- For rootfs: device-native libarchive headers/libraries and a working `libarchive.pc` discoverable through native `pkg-config`. Set `PKG_CONFIG_PATH`/`PKG_CONFIG_LIBDIR` for the bootstrap as required. Do not point them at Linux or simulator libraries.
- Sufficient device disk and memory. Default parallelism is two; `--jobs 1` is safer on constrained devices. Full source copies are used for isolation; no build cache is assumed.

The driver compiles, links and runs a real iPhoneOS C probe before starting stages. A broken linker, missing runtime or AMFI restriction is an actual failure, not a bypassed check. **The adapter performs no signing**: if the execution environment requires separately signing newly linked tools, supply a trusted compiler wrapper that follows your environment's policy, or perform that provisioning outside this driver. No root privileges, SDK download or package installation is requested by the driver.

## Environment contract

```sh
export SDKROOT=/absolute/path/to/iPhoneOS.sdk
export CC=/absolute/path/to/native/clang
export AR=/absolute/path/to/native/llvm-ar
export RANLIB=/absolute/path/to/native/llvm-ranlib
export STRIP=/absolute/path/to/native/llvm-strip
export VDSO_CC=/absolute/path/to/clang-with-aarch64-elf-backend
export VDSO_LD=/absolute/path/to/ld.lld
# Optional: PKG_CONFIG, PKG_CONFIG_PATH, PKG_CONFIG_LIBDIR
# Optional: VDSO_CFLAGS and VDSO_LDFLAGS for this ELF toolchain only.
```

Tool variables are parsed with shell quoting into argument arrays; commands are not evaluated through a shell. SDK/source/work paths may contain spaces. `VDSO_LD` must implement the GNU/LLD ELF options `-m aarch64elf -shared --hash-style=sysv -T`; passing Apple ld fails. VDSO compilation uses `-nostdlibinc -ffreestanding`, preserving clang's resource headers for stdint/stddef but excluding Darwin's libc headers.

## Read-only planning

```sh
python3 deps/apelin-native.py --plan --stage ish --stage lame --stage rootfs
python3 deps/apelin-native.py --plan --stage ffmpeg
```

`--plan` creates no directories, does not run compilers and does not download anything. Exit zero means the **plan was printed**, not that any build succeeded: the JSON includes `buildPerformed:false` and `buildSucceeded:false`, and lists unsupported stages. Missing tool availability is not masked as a successful preflight.

## Build iSH and LAME

```sh
python3 deps/apelin-native.py --build --stage ish --stage lame --jobs 2
```

The iSH source defaults to `deps/ish`; `--source-root /absolute/path/to/ish` overrides that directory. It must be the exact fork revision recorded in `deps/ish-source.json`:

```
0fd17a135e78b7a0cf08a4f5831217bbb76ed22f
```

The driver checks this provenance record, the required source layout and native-offload API. The JSON record is provenance, **not** a cryptographic attestation of every subsequently edited source file. Keep the restored tree immutable and independently verify its original archive/source hashes if importing from elsewhere. No `.git` directory or git initialization is needed.

The generated Meson cross file describes Darwin/aarch64/iOS explicitly and sets `needs_exe_wrapper=true`; this keeps CLI-only native targets out of the app-library build. It uses:

```
-Ddefault_library=static -Dkernel=ish -Dengine=asbestos
-Dguest_arch=arm64 -Djit=true -Djit_emit=false
-Dlog_handler=nslog -Db_ndebug=true
```

Two changes are applied **only to the temporary source copy**:

1. Replace upstream VDSO compiler autodetection and its empty-file fallback with a Meson target copying the separately built, validated real ELF VDSO.
2. Replace the whitespace/fixed-tail parsing in `tools/staticdefine.sh` with an argv-aware offset-header generator. It refuses an empty generated `cpu-offsets.h`.

Each published static library is parsed as an ar archive and every object is checked for arm64 Mach-O object format; non-iOS platform load commands and simulator/macOS objects are rejected. A library with no compiled object members is rejected.

AOJIT acceleration images are deliberately not assembled. Instead the driver compiles `void ish_aot_none(void) {}` for iPhoneOS and creates/validates a real `libish_aot.a`. This preserves the main target's `-force_load` input without pretending to supply AOT images. The AOT-only runtime never enables runtime code emission.

LAME is built before any future FFmpeg stage. It uses the original static-library/no-frontend/no-decoder configure options, native iPhoneOS flags and no automatic downloads.

## Convert a real Alpine rootfs

Obtain an official Alpine **AArch64** minirootfs and its independently trusted SHA-256 separately. The driver neither chooses a moving release nor downloads the archive.

```sh
python3 deps/apelin-native.py --build --stage rootfs \
  --minirootfs /absolute/path/alpine-minirootfs-VERSION-aarch64.tar.gz \
  --minirootfs-sha256 REPLACE_WITH_THE_ACTUAL_64_HEX_SHA256
```

The rootfs stage builds `tools/fakefsify` with the same iPhoneOS source/toolchain staging, so it also requires the VDSO tools. Missing device libarchive prevents that target from building; no preexisting executable or dummy rootfs is substituted.

Input validation checks the digest, path traversal, a bounded member count, `bin/sh` and the AArch64 musl loader. Only native `fakefsify` converts it. The produced SQLite metadata must pass `PRAGMA integrity_check`, and WAL is checkpointed before packaging. ZIP members use:

```
alpine-rootfs/meta.db
alpine-rootfs/data/...
```

This stage intentionally retains the imported Alpine configuration, rather than rewriting files behind fakefs metadata. Minis's original `RootfsPatch.bundle` is exported by `--stage ish`; the app applies its usual startup overlay. This is not byte-identical to upstream `prepare_alpine_rootfs.sh`'s additional convenience profile/network edits. Validate first-boot behavior on device.

## Output and failure semantics

- Every selected stage uses a fresh directory under `deps/.apelin-native/`; temporary trees are removed after the stage.
- Files are published only after the stage's validation. Individual files use replace-after-copy; publication of multiple output directories is **not** globally transactional.
- A failed later stage may leave an earlier completed stage's outputs. Failure JSON says so and does not claim the full run succeeded.
- `deps/.apelin-native/last-success.json` is written only after **all selected implemented stages** finish. It describes selected stages only and explicitly excludes the full app, FFmpeg and packaging. An older receipt is not evidence that a later invocation succeeded: use the current process exit status.
- Exit **0**: requested plan printed, or selected implemented build stages completed.
- Exit **2**: invalid arguments, unsupported stage, wrong host, missing tool/input, compilation/validation failure.

## FFmpeg port still required

Do not mark `ffmpeg` supported until the driver can independently validate a local FFmpeg 6.1.2 source/archive digest, apply the repository's reset-statics patch, compile `fftools_stdio_redirect.c/.h`, preserve `ffmpeg_main`/ffprobe and resettable globals, and produce the umbrella FFmpeg plus six libav/sw frameworks with verified install names and dependencies. A prebuilt stock FFmpeg framework is not ABI-equivalent. Optional Metal filters require an explicit, verified compiler/metallib path or a disclosed disabled-filter configuration. Preserve the LGPL build settings.

## Portable tests

```sh
PYTHONDONTWRITEBYTECODE=1 python3 tools/native-tests/test_apelin_native.py
```

Ten tests pass: read-only planning, invalid inputs, fail-before-build unsupported stages, non-Darwin rejection, archive validation, wrong ELF/platform rejection, argv-aware offsets with space-containing paths, symlink-output escape rejection, an **actual AArch64 VDSO C+assembly compile and ELF link**, and an **actual arm64-apple-ios16.0 AOJIT stub compile plus llvm-ar archive**. The last two use available clang/LLD/LLVM tools and are skipped if unavailable. The Mach-O test uses no SDK headers and does not execute its object. These are not iOS execution tests. Target-device acceptance still needs real iSH/LAME/fakefsify builds, shell boot and an exit-zero guest command, not only a successful app launch.
