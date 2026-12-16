# Isolated DevKit service source build (no Mac)

`tools/devkit-build.py` compiles **only** the isolated `DevKit/Apelin` daemon and five service workers using the on-device Apelin `swiftc`. It does not compile the Apelin UI, invoke Xcode/SwiftPM, fetch an SDK or dependencies, sign, install, start services, or substitute prebuilt final executables. Python 3's standard library is sufficient for the driver.

## What is implemented, and what is not

Implemented: actual Xcode source-membership inventory, explicit direct `swiftc` invocations, offline dependency-artifact verification, exact compiler/SDK/resource matching on `--build`, six real compile/link commands, atomic all-products publication, and a staging report. The final daemon/workers always come from those commands.

**Not implemented: an on-device resolver/builder for the full transitive Swift package graph.** You must already have a prepared, trusted, source-built dependency cache for the same isolated vendor tree and device environment. The agent/diagnostics workers pull a large graph, including package binary dependencies, generated SwiftPM accessors, C modules, and potentially macro/plugin requirements. This driver does not pretend those are ordinary globally globbed Swift files. Missing/incompatible modules, libraries, compiler plugins, or generated sources are explicit blockers, not a successful no-op. There is no bundled usable cache and no claim that an iOS build has already passed.

## Isolation and source membership

Required source namespace: `dev.openminis.devkit`; Mach service `dev.openminis.devkit.service`; approved client `/Applications/Minis.app/Minis`. The driver checks the isolated service/client/path markers before building.

It imports `Project` from the sibling `apelin-preflight.py` to read the actual `Apelin.xcodeproj` target membership, including synchronized directories and target-specific exclusions. No global `find *.swift`, UI sources, or tests are compiled. Unexpected native dependencies, scripts/copy phases, non-Swift sources, per-file flags, or unresolved synchronized overrides fail closed instead of silently being skipped.

| Xcode source target | Product filename | Path relative to the output root (then bootstrap prefix) |
|---|---|---|
| Apelind | minis-devkitd | /usr/libexec/minis-devkitd |
| WorkerEnvironment | apelin-environment | /usr/libexec/minis-devkit/apelin-environment |
| WorkerBuild | apelin-build | /usr/libexec/minis-devkit/apelin-build |
| WorkerAgent | apelin-agent | /usr/libexec/minis-devkit/apelin-agent |
| WorkerDiagnostics | apelin-diagnostics | /usr/libexec/minis-devkit/apelin-diagnostics |
| WorkerLogReader | apelin-log-reader | /usr/libexec/minis-devkit/apelin-log-reader |

Current inventory is 79 daemon Swift files and one Swift entry point per worker. This is reported dynamically, not hard-coded. Rootless/bootstrap prefix handling and final entitlements/signing belong to the main staging layer, not this compiler.

## Use from an Apelin project terminal

First configure and self-test a Swift-enabled toolchain and compatible iPhoneOS SDK in Apelin. A C-only toolchain is insufficient. The driver's default target is `arm64-apple-ios16.0`, independent of the compiler's own host OS requirement. It deliberately supports only reviewed arm64 device targets, not simulator/macOS/arm64e-only output.

```sh
# Never compiles. Without a cache, reports an unresolved-link blocker.
python3 tools/devkit-build.py --plan

# Actual complete argv, including full link input paths, after cache checks.
python3 tools/devkit-build.py --plan --cache /path/to/cache/cache.json

# Print environment/source fingerprints to assist cache preparation.
# This runs only swiftc --version; it is NOT a dependency builder or attestation.
python3 tools/devkit-build.py --describe-inputs

# Compile all six targets using prepared dependencies, without signing/installing.
python3 tools/devkit-build.py --build \
  --cache /path/to/cache/cache.json \
  --output build/devkit-native \
  --report build/devkit-native.report.json
```

`APELIN_TOOLCHAIN_BIN/swiftc` and `SDKROOT` are used by default. Explicit `--swiftc`, `--sdk`, and `--resource-dir` override them. The default Swift resource directory is `../lib/swift` beside the toolchain bin directory; set it explicitly if the prepared toolchain has another layout. Do not guess a randomized RootHide jbroot. No `xcrun`, `xcodebuild`, Mac service, or remote builder is used by the driver.

`--configuration Release` is the default (`-O -whole-module-optimization`); Debug uses `-Onone -D DEBUG`. Native targets retain Swift 5 language mode, ConciseMagicFile, selected SDK/target, `Shared/XPCShim` for `CAppXPC`, and the daemon's `CIrisinExternalXPC` include path. Direct package modules and transitive static objects/libraries are supplied by the cache. The linker is instructed not to ad-hoc sign; the staging layer must sign every executable/library with its appropriate entitlements. dSYM generation is not currently implemented.

## Offline cache contract, schemaVersion 1

All cache paths are relative to the directory containing `cache.json`; no absolute/escaping paths or symlinks are accepted. Every artifact and every file under an include/module/framework search directory must appear in `files` with its actual SHA-256. Copying only `.build` from another SDK/compiler is not sufficient.

Illustrative structure (placeholders are **not** usable hashes or artifacts):

```json
{
  "schemaVersion": 1,
  "provenance": {
    "sourceTreeSha256": "<hash of entire isolated DevKit/Apelin tree>",
    "builtFromSource": true,
    "builder": "<actual source revisions, dependency pins and reproducible preparation procedure>"
  },
  "environment": {
    "target": "arm64-apple-ios16.0",
    "configuration": "Release",
    "sdkTreeSha256": "<entire selected SDK tree hash>",
    "swiftcSha256": "<actual swiftc executable bytes hash>",
    "swiftResourceTreeSha256": "<entire selected Swift resource directory hash>",
    "swiftVersion": "<exact stripped swiftc --version output>"
  },
  "files": {
    "modules/ApelinCore.swiftmodule/arm64-apple-ios.swiftmodule": "<sha256>",
    "lib/libApelinCore.a": "<sha256>"
  },
  "targets": {
    "Apelind": {
      "products": ["ApelinCore", "ApelinProtocol", "ApelinToolHost", "ApelinToolCore"],
      "moduleSearchPaths": ["modules"],
      "includePaths": [],
      "frameworkSearchPaths": [],
      "linkInputs": ["lib/libApelinCore.a", "<every other required static library/object in link order>"],
      "frameworks": [],
      "libraries": []
    }
  },
  "runtimeCopies": []
}
```

Provide **all six** `targets` records. `products` must exactly match the PBX inventory, including order; obtain each list with `--plan`. Every direct product must have a prepared `.swiftmodule`/`.swiftinterface` in a declared module directory. Include all transitive modules, modulemaps, headers, static archives, object files, generated accessors and required system framework/library names. The driver verifies bytes but does not infer a missing package dependency graph. Link inputs accept hashed ar archives (`.a`) and Mach-O `MH_OBJECT` (`.o`) only, never final executables. Arbitrary extra compiler/plugin flags are not accepted by this cache schema; a graph requiring a compiler plugin not covered by the prepared modules needs an explicit reviewed port.

Optional `runtimeCopies` entries are `{ "path": "bundles/Some.bundle", "destination": "Some.bundle" }` or a flat `libSomething.dylib` copy. Bundle members/library bytes must be in `files`. Libraries must be thin Mach-O `MH_DYLIB`. Destination names are restricted to flat `.bundle`/`.dylib` names; final daemon/worker filenames cannot be supplied through this route. Include resource bundles that prepared package accessors actually expect. These resources are copied beside workers under `OUTPUT/usr/libexec/minis-devkit/`; the daemon is at `OUTPUT/usr/libexec/minis-devkitd`. Runtime lookup paths must agree with that nested engine-root layout; this driver does not rewrite compiled bundle-accessor paths or dylib install names.

Hashes are **integrity/consistency checks**, not proof a third-party cache builder is honest. Trust and review the cache publisher and its pinned dependency sources. `builtFromSource` is a provenance assertion, not a cryptographic attestation. A malicious Swift interface/module/plugin is compiler input; this is not a sandbox.

### Tree hash format

`tree_sha256` walks all entries, including hidden files, without following directory links. It sorts by relative POSIX path and hashes UTF-8 records:

- Regular file: `F + NUL + relativePath + NUL + lowercaseSHA256(fileBytes) + LF`
- Symlink: `L + NUL + relativePath + NUL + literalLinkTarget + LF`

Symlinks must resolve inside the tree. Directories/permissions are not hashed. No `.git`, lockfile, source or test exclusions are applied. Consequently namespace/source/package-pin edits invalidate the cache. SDK/resource hashes can be expensive; a cached marker alone is never accepted as verification.

## Staging report and failures

The default report is the sibling `OUTPUT.report.json`, not inside the product directory. `--build` invalidates a prior success report before validation. Success is published only after all six actual `swiftc` commands return success, every produced file is a thin arm64 `MH_EXECUTE`, and source/cache hashes remain stable. Outputs are staged in a temporary directory; an existing output directory is refused to avoid stale fallback. Choose a fresh output or deliberately remove the old generated products yourself.

Success report fields include:

```json
{
  "schemaVersion": 1,
  "buildAttempted": true,
  "compilationSucceeded": true,
  "configuration": "Release",
  "target": "arm64-apple-ios16.0",
  "sourceInputs": [{"path": "DevKit/Apelin/Workers/Build/main.swift", "sha256": "<actual hash>"}],
  "outputs": [{"path": "/absolute/products/usr/libexec/minis-devkit/apelin-build", "sha256": "<actual hash>"}],
  "blockers": [],
  "signed": false,
  "installed": false,
  "commandsExecuted": 6
}
```

The real `sourceInputs` covers **all selected native source files**, PBX configuration and C shim inputs. Whole-vendor provenance also binds prepared package source inputs. `outputs` includes all six produced binaries and any explicitly copied resource/library files, each with absolute path and SHA-256. Main staging must recheck the report, source hashes, destination binaries/platforms, runtime dependencies, and entitlements before signing/packaging.

Failure exits nonzero with `compilationSucceeded: false`, `outputs: []`, and specific `blockers` in the report when its path is safe to write. No generated binary is accepted as a success fallback. A failed run never claims installation or signing. `--plan` is not a build-success report; without `--cache` its commands are explicitly incomplete at the dependency-link stage. Even a cache-backed plan does not execute/verify the actual device compiler or hash the SDK; `--build` performs those checks.

## Host-only fixture tests

```sh
python3 -m unittest discover -s tools/devkit-build-tests -v
```

Tests cover synchronized target membership/exclusions, unsupported compiler overrides, command shims/source selection, content/hash mismatch, include-directory injection, wrong source revision/target, and rejection of a final executable renamed as a link object. They do not prove that the transitive package cache builds or that the services launch on iOS.
