# Source dependency-cache producer for Apelin-only device builds

`tools/devkit-cache-build.py` adds an executable **source preparation path**, not a prebuilt engine download. It produces the schema consumed by `tools/devkit-build.py` only after real SwiftPM compilation and forced dependency-link checks. It does not modify vendor/runtime/project files, obtain SDKs, sign, install, start services, or compile final daemon/worker entry points.

## Current truthful readiness

This checkout does **not** contain the complete, source-ported transitive package graph or a prepared usable cache. No iOS build was performed during implementation. `--plan` is useful now; `--build` will fail until its explicit prerequisites are present.

Apelin's ability to run `swiftc` does **not** imply it ships a working `swift build` / `swift-package` frontend and SwiftPM manifest host runtime. The producer invokes the selected device `swift build --help` and requires its real `--triple`, `--sdk`, `--scratch-path`, `--disable-automatic-resolution`, and `--show-bin-path` support before creating a workspace. A missing frontend is a hard, explanatory error, never a Mac fallback.

The upstream graph references `libarchive.xcframework`, `libgit2.xcframework`, `swift-nio`, `icli`, and `kwwk`, with additional transitive dependencies. Binary targets and compiler/build plugins are **not accepted as source-built**. Their manifests produce explicit blockers. This includes package wrappers that download a precompiled XCFramework despite being cloned from source. A separately reviewed source port is needed; this script does not invent one or silently fall back to those binaries. A package graph requiring unsupported host macro executables is blocked rather than assuming a macOS macro plugin can run on jailbroken iOS.

## Commands

```sh
# Read-only: actual six-product build argv, generated wrapper text and blockers.
python3 tools/devkit-cache-build.py --plan

# Inspect the offline graph using reviewed local source mirrors.
python3 tools/devkit-cache-build.py --plan --sources /device/prepared/source-catalog.json

# On the iOS device, only with the prerequisites below already prepared:
python3 tools/devkit-cache-build.py --build \
  --sources /device/prepared/source-catalog.json \
  --work /device/builds/devkit-cache-new \
  --swift "$APELIN_TOOLCHAIN_BIN/swift" \
  --sdk "$SDKROOT"

# The produced manifest is then consumed by the source-only engine driver:
python3 tools/devkit-build.py --build \
  --cache /device/builds/devkit-cache-new/cache.json \
  --output /device/builds/devkit-engine-new \
  --report /device/builds/devkit-engine-new.report.json
```

The commands use no `xcodebuild`, `xcrun`, Mac SDK service, or network package downloader. `--swiftc` and `--resource-dir` may be specified separately. Default compiler resources are the selected toolchain's `lib/swift`. Default target/configuration are `arm64-apple-ios16.0` / Release. The SDK and the compiler's host-OS requirements are separate.

`--work` must be new and persistent: it contains the wrapper package, actual SwiftPM build outputs, and final `cache.json`. It must not overlap vendor sources, SDK, resource directory, or source mirrors. A failed workspace is diagnostic material, not a usable cache; choose a new one for retries. No cache-success manifest is published on failed compilation or closure checking.

## Offline source catalog

Schema:

```json
{
  "schemaVersion": 1,
  "packages": [
    {
      "url": "https://github.com/example/dependency.git",
      "path": "/device/prepared/dependency",
      "revision": "<40-character reviewed commit>",
      "treeSha256": "<64-character actual source tree hash>"
    }
  ]
}
```

Supply every remote URL in the complete transitive graph; a missing literal URL is a plan blocker. Paths may be absolute or relative to the catalog. Each must be a clean local Git checkout, including no untracked source files, with a real `Package.swift`, matching HEAD and source-tree hash. The canonical vendored Xcode `Package.resolved` is checked where it pins that URL. Arbitrary different versions are not treated as equivalent inputs.

Catalog tree hashing uses the same sorted F/L record format as `devkit-build.py`, excluding **only the checkout root `.git`**; Git HEAD and cleanliness are verified separately. All hidden source/package files otherwise count. Example inspection from Python (does not write or bless provenance):

```python
import importlib.util
from pathlib import Path
p = Path('tools/devkit-cache-build.py')
s = importlib.util.spec_from_file_location('cache_producer', p)
m = importlib.util.module_from_spec(s)
s.loader.exec_module(m)
print(m.source_tree_hash(Path('/device/prepared/dependency')))
```

The producer configures SwiftPM URL mirrors to these local `file://` repositories and sets `GIT_ALLOW_PROTOCOL=file` and `GIT_TERMINAL_PROMPT=0`. Resolution may clone local repositories and rewrite the wrapper lockfile; it cannot use HTTPS Git transport. Actual resolved revisions must be from the reviewed catalog. Source manifests are executable trusted code, and this mechanism is **not a malicious-manifest/network sandbox**. It intentionally rejects discovered binary/plugin declarations before resolution, rather than allowing a binary-asset download.

## How dependency aggregation is built

The wrapper is generated under `WORK/Package`, not committed into vendor. It references the four local isolated packages ApelinKit, ApelinToolHost, ApelinAgent, and ApelinDiagnostics. Product dependencies are taken from the actual six PBX service targets, not the UI and not a global Swift-file glob.

It declares six explicit `.library(type: .static)` products, one per service target:

- `DevKitCache_Apelind`
- `DevKitCache_WorkerEnvironment`
- `DevKitCache_WorkerBuild`
- `DevKitCache_WorkerAgent`
- `DevKitCache_WorkerDiagnostics`
- `DevKitCache_WorkerLogReader`

Each has a minimal anchor source plus explicit local package-product dependencies. The script runs **six actual** `swift build --product ...` commands with a device triple, selected SDK, selected configuration, and `--disable-automatic-resolution`. It uses SwiftPM's real `--show-bin-path` result; it does not guess a host-vs-device build directory or gather unrelated `.a` files.

A recognized output layout must contain the actual named `libDevKitCache_*.a` products and `Modules/`. Generated C modulemaps are accepted only when their header/umbrella paths are relative and stay inside their hashed include directory. Absolute/out-of-cache headers require a source relocation port and fail explicitly. Selected binary framework outputs are rejected. SDK or toolchain files are never copied into the dependency cache.

**Archive existence is insufficient.** After building, the producer links an unsigned arm64 device executable for each dependency closure, imports the selected direct modules, and passes the aggregate archive with `-force_load`. This exposes unresolved native/transitive libraries even when the tiny anchor itself would not reference their symbols. These probes are never run, are removed on success, and cannot be substituted for engine executables. Missing frameworks/libraries fail the link; the producer does not claim all static SwiftPM archives automatically embed every binary dependency.

For known, reviewed system link requirements, optional `--link-recipe recipe.json` accepts:

```json
{
  "WorkerDiagnostics": {"frameworks": ["Foundation"], "libraries": []}
}
```

Only target-name entries with simple `frameworks`/`libraries` names are supported. No arbitrary compiler commands, opaque object fallback, or plugin-execution flags are accepted.

## Published cache

After real builds and forced links, the producer hashes module files, all declared include-directory content, exact aggregate libraries, and package `.bundle` resources. It binds the result to:

- full isolated `DevKit/Apelin` tree hash;
- selected target/configuration;
- compiler executable SHA-256 and exact `swiftc --version`;
- full SDK and Swift-resource tree hashes;
- producer recipe hash, actual resolved lockfile hash, and reviewed source catalog records.

It validates `cache.pending.json` through the **actual consumer's** `read_cache` and runtime-copy validators, then renames it to `cache.json`. Runtime bundles retain their SwiftPM names for copying beside the isolated workers. It does not rewrite generated resource-accessor paths, dylib install names, or macro execution requirements; incompatible layouts remain blockers.

Success reports `cacheProduced:true`, `productsBuilt:6`, `closureProbesLinked:6`, `engineCompiled:false`, and the absolute cache path/SHA-256. Failure returns exit 2 with `cacheProduced:false`, `engineCompiled:false`, and precise blockers. A read-only plan always reports `cacheProduced:false`; zero plan exit status is not a claim that the graph builds.

## Main app cache is a separate unresolved graph

This producer is **only for isolated DevKit engine dependencies**. It does not manufacture the different alias/sourcePaths/artifacts/resource cache required by `minis-compile.py` and `docs/DEVICE-DRIVER.md`. Main-app UI packages, iSH/native dependency archives, generated headers, compiled asset catalogs/storyboards/localizations, and their source provenance still require that separate preparation path. An engine cache must not be relabeled as a main-app cache.

SHA-256 and Git consistency are not publisher authentication. Review the source catalog and builder independently. The produced cache is only as trusted as those sources, SwiftPM, the immutable SDK/toolchain, and this preparation environment.
