# AGENTS.md

Repackaging notes for [libgit2](https://github.com/libgit2/libgit2) as a Swift
package. `README.md` is for people consuming the package; this file is for
whoever changes how it is built.

## What this repo is

A build pipeline plus a thin Swift wrapper. There is no libgit2 source here --
it is cloned at a pinned commit into `build/src` and compiled into one static
xcframework for iOS, the iOS Simulator and macOS.

```
Upstream.versions          the pin: repo + version + 40-char commit
Script/                    the whole build, one concern per script
Sources/GitKit/            @_exported import libgit2, plus the system link flags
Tests/GitKitTests/         a real depth-1 single-branch clone over HTTPS, and a cancel
Package.swift              GENERATED -- edit Package.swift.template instead
```

## The pipeline

```
fetch-upstream.sh      clone libgit2 at its pinned commit
build-variant.sh       one xcframework variant: per-arch cmake builds, then lipo
build-platform.sh      the variants of one platform group (CI fans these out)
merge-xcframework.sh   stage a .framework per variant, xcodebuild -create-xcframework,
                       copy the licence notices into the xcframework
build-manifest.sh      render Package.swift.template with the URL and checksum
build.sh               all of the above in one process, for working on the build
```

`build-variant.sh` owns every per-platform decision -- SDK, architectures,
deployment target, CMake flags. `build-platform.sh --list` is the single source
of truth for which variants exist; `merge-xcframework.sh` asks it.

## Things that will bite you

**The headers under `git2/sys/` include their siblings as `"git2/common.h"`.**
In a framework nothing on the include path ends above `git2/`, and `git2.h`
reaches `git2/sys/credential.h` through `deprecated.h`, so the module failed to
build with "'git2/common.h' file not found". `build-variant.sh` rewrites those
includes to paths relative to the including file and fails if any are left.

**`regcomp_l` is unavailable on iOS**, so libgit2's probe misses and it quietly
compiles its bundled PCRE2 instead. `build-variant.sh` names `regcomp` on iOS.
Read the "Enabled features" block the build prints; a configure that succeeds
proves very little.

**A transfer-progress callback's return value is handed back as is.** Returning
-1 to cancel makes `git_clone` return -1, indistinguishable from a network
failure; return `GIT_EUSER` and test for it. `testCancelFromProgress` pins
that.

**BSD `seq 1 0` counts down.** It printed two lines and turned
`"git2/credential_helpers.h"` into `"../../credential_helpers.h"`.

**`otool -l` reports one architecture of a fat archive whose slices share a cpu
type** -- the arm64/arm64e case -- so `merge-xcframework.sh` thins each slice
before reading the minimum OS.

## Dependencies

zlib, iconv, Security (SecureTransport), CommonCrypto and CoreFoundation come
from the SDKs and are linked via `linkerSettings` in `Package.swift.template`
(and `link` lines in the module map, for Xcode projects using the xcframework
directly). xdiff, llhttp and sha1dc are libgit2's own `deps/` and are compiled
into `libgit2.a` by its CMake.

SSH is libgit2's `exec` transport, which runs OpenSSH. libssh2 is not used: it
has no CommonCrypto/SecureTransport backend and would drag in OpenSSL or
mbedTLS. NTLM is off: ntlmclient ships without a licence file and is only for
corporate proxies.

Anything added must have its notice copied into `LICENSE` and into the
`Licenses/` folder `merge-xcframework.sh` writes.

## Releases

Every published binary comes from the **Build libgit2** workflow. Do not
publish a locally built zip: the point of `upstream.<ref>.<rev>` is that the
binary is traceable to a commit and a CI run.

- `upstream.<12-char libgit2 ref>.<rev>` holds `libgit2.xcframework.zip`.
- `<major>.<minor>.<patch>` is the package release consumers resolve. The
  workflow rewrites `Package.swift`, pushes it, then tags *that* commit.

`Script/next-tag.sh` computes both against `origin`. It exits non-zero when it
cannot reach the remote; never treat that as "no tags yet".

`resolve-upstream.sh latest` only moves within the pinned major.minor. Moving
to a new libgit2 series is a hand edit of `Upstream.versions` and, because the
C API changes, a new package minor or major (dispatch the workflow with
`package_version`).

## Working locally

```bash
./Script/build.sh          # everything; a couple of minutes, leaves BinaryTarget/ in place
swift test                 # clones from github.com
./Script/test.sh           # builds the package for each destination, then swift test
```

`build.sh` leaves the unzipped framework in `BinaryTarget/`, which
`Package.swift` prefers over the released URL. SwiftPM caches the evaluated
manifest on its contents, so going back to the released binary takes
`rm -rf BinaryTarget .build && swift package purge-cache`.

## Conventions

- `Package.swift` is generated. Change `Package.swift.template`.
- Comments explain why, not what.
- Shell scripts: `set -e`, `cd` to the repo root, refuse to run if `.root` is
  missing.
- A change to the build is not done until something links against it and the
  clone test passes.
