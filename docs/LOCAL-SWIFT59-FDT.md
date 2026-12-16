# Formats / Toolchain / Diagnostics — local Swift 5.9.2 backport

Date: 2026-12-06. Target: original iPhone Apelin, Swift 5.9.2 + SDK 17.2,
iOS 16.1.1. The earlier basic SwiftUI reported-pass is NOT a full build.

## Delivered source changes

Only the three owned packages, new `tools/local-backport-fdt-*`, this
`docs/LOCAL-SWIFT59-FDT*` evidence, and new `deps/local-swift59/` were edited.
Kit / Agent / ToolHost / Runestone and existing tools were not edited here.

* Formats: tools 6.0 / language 6 -> tools 5.9 / `swiftLanguageVersions: [.v5]`.
* Toolchain: tools 6.0 / new `swiftLanguageModes` API -> tools 5.9 and the
  PackageDescription 5.9 `swiftLanguageVersions` API; existing v5 kept.
* Diagnostics: tools 5.10 -> 5.9 (default Swift language 5). All products,
  targets, platform floors, ConciseMagicFile settings and test resources kept.
* 56 production Swift files have **only 297 final parenthesized comma tokens
  removed**. Original-to-patched byte equality after that exact AST transform
  was checked for every production file. Initializers, protocol requirements,
  function types, nested tuples and calls are covered, not only manifests.
  No source algorithm, error path, codec, signer, worker or symbolicator was
  removed. Arrays/dictionaries and strings/comments are not text-regex edited.
* All 98 Swift Testing test declarations were migrated to 98 discoverable
  XCTest methods. Every assertion/require expression, expected error value,
  async error closure, parameter collection, Cartesian product, tuple dataset
  and enable condition is retained. Case helpers prevent a return in one
  parameter case from skipping later cases. Enable traits become XCTSkipUnless.
  XCTest support performs real assertions and throwing requirements, not stubs.
* DownloadTests' serialized Suite becomes a native XCTestCase. Swift 5.10
  `nonisolated(unsafe)` fixture variables become NSLock-protected state;
  callback body/mode snapshots are atomic and the shared missing-header counter
  increments under that lock. Added concurrent-update and thrown-lock-release
  XCTest cases (source provided; not executed without Swift).
* Existing Sendable and @unchecked Sendable contracts and synchronous locks in
  production stay intact; they are not blanket-erased or replaced by MainActor.
  Swift 5 mode is an explicit language backport, NOT proof of Swift 6 race safety.

## Exact local dependencies

`SOURCE-LOCK.json` records original per-file SHA-256, archive SHA-256, exact
commit and each patched file SHA-256; pristine source archives are retained.

* icli `bd25a1d08ce951e10ac4ee572f432550525bd353` (1.0.0), all source/tests/licenses.
* ArchiveKit wrapper `554c59260965ac6afac43cfa6e813ea73917ac9d` (1.0.1), matching
  Diagnostics' original resolved version. Formats' original resolved 1.0.0
  (`82687c75e530917b7fbeb15cd5f9369524637155`) is recorded by the original hashes
  and patch; its original manifest allowed 1.0.1. No behavior compatibility
  claim beyond retaining the wrapper's real implementation is made.
* ArgumentParser **1.3.1**, `46989693916f56d1186bd59ac15124caef896560`, tools 5.7,
  replacing the original resolver's 1.8.2 selection. Full implementation and
  tests retained. CLI API typecheck against this selection remains pending.

Formats and Diagnostics now point at `../../../../deps/local-swift59/...`;
icli points at its sibling local ArgumentParser and ArchiveKit packages.
The local package basename/identity remains `libarchive.xcframework`.
Diagnostics explicitly declares IcliLaunch and IcliSystem products which its
real IcliKitSurface source already imports. Three package lockfiles and icli's
lock use SwiftPM schema v2; stale pins for those now-local identities removed.

icli sources have final parenthesized commas normalized. Its syslogEntries
uses the older synchronous AsyncStream builder initializer rather than requiring
makeStream; bufferingOldest, positive-buffer validation, yield termination,
onEnd finish, onTermination cancel and stream lifetime capture all remain.

### Native sources fetched, NOT a closed source build

`NATIVE-SOURCE-LOCK.json` precisely locks all four trees (2,911 source files):

* libarchive `0c48412be2d94afe1859a807ea7896a18d8900bd` (3.8.10)
* xz/liblzma `d3e650e63c110e830fd5391e7f8b45df0b91d3da` (5.8.4)
* zstd `f8745da6ff1ad1e7bab384bd1f9d742439278e99` (1.5.7)
* lz4 `ebb370ca83af193212df4dcbadcc5d87bc0de2f0` (1.10.0)

Sources, headers, tests, build systems and licenses are under native-sources/;
wrapper build scripts and Vendor configuration are retained. **The wrapper's
real manifest STILL has binaryTarget branches.** Downloading the true C source
does not close the build edge. No binary artifact was downloaded to disguise
this, and no system-libarchive/codec-removing stub was substituted.

Remaining native work: iPhone-native C/ObjC configuration and generated headers;
all four libraries' consistent static build; preserving libarchive's enabled
format/filter set and fork handling; module map and transitive system linkage
(z, bz2, iconv, xml2); replacing both wrapper binaryTarget branches with a tested
source graph; link/load/function tests on iOS 16.1.1. Existing wrapper scripts
use host Apple tooling and do not yet establish an on-iPhone source build.

## Executed verification and limits

* No swiftc was found; Linux clang 19.1.4 is available. **No Swift compilation,
  SwiftPM manifest evaluation, Swift semantic typecheck, XCTest execution,
  Apple SDK link or device runtime test was executed here.**
* `python3 -m unittest discover -s tools/local-backport-fdt-tests -v`: 22/22 pass
  (18 migration tests and four source-integrity/lifecycle/closure checks).
* Existing `tools/probe-tests`: 18/18 pass; these test probe behavior with test
  fixtures, NOT a real installed Swift compiler.
* Existing `tools/source-requirements-tests`: 22/24 pass. Two fixed checkpoint
  expectations still require minimum tools 6.0 and see actual 5.9 after
  backport/integration. Existing tool/tests were intentionally NOT changed.
* Linux clang compiled the real pinned lz4.c with the checked-in roundtrip
  harness. Compression/decompression roundtrip and insufficient-output negative
  test pass. This is Linux C evidence, not iOS linkage or all-codec validation.
* Static audit visits 303 Swift files. No remaining parenthesized trailing comma
  tokens, Swift Testing macros or code-level nonisolated(unsafe) modifiers were
  found in audited package source/test scopes. No modern syntax findings.
* Raw tree-sitter reports 62 errors in five files; **not a clean syntax pass**.
  Three were already parser-error files in original package sources:
  DependencyClosure.swift, IPSDecoder.swift (contextual prefix identifier), and
  DiagnosticsService+ConfirmLoaded.swift (contextual final identifier). Two are
  upstream icli manual test files ArchiveLocale/main.swift and HostSoak/main.swift
  (including @convention(c) handling). Full raw locations are preserved, not
  hidden behind a whitelist. tree-sitter is not a Swift 5.9 grammar/type checker.
* `local-backport-fdt-audit.py --require-source-closure` returns **2**, correctly
  rejecting the still-open binaryTarget and missing fixtures; default audit
  exit 0 means only source-pattern checks, never compilation/closure success.

## Additional non-closed edges

Original checkpoint3 lacks Formats' declared Fixtures/binaries, Fixtures/input
and Fixtures/expected directories. Their genuine build scripts and test logic
are preserved; no empty replacement fixture was fabricated and tests were not
skipped to manufacture a pass. Toolchain and crash-symbolication test fixtures
also need their real Apple-produced Mach-O/dSYM material checked on device.
Diagnostics' ApelinKit dependency is outside this task's ownership and requires
main-thread integration. Other packages may still reference a second remote or
local libarchive identity; unify every selected graph edge with this reviewed
local package (or the eventual single source-built replacement), rather than
silently using two same-named targets.

Artifacts: HASHES.json has all 171 original files plus additions, original and
patched SHA-256, per-change rationale, and no-deletion evidence. FDT.patch has
the complete three-package textual diff. TRANSFORM*.json records AST changes;
AUDIT.json / SYNTAX.json retain raw static findings. These establish source
provenance and bounded source checks, NOT compiler acceptance.
