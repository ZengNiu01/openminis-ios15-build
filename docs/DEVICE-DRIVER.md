# Direct device source compiler

`tools/minis-compile.py` is an executable Python 3 standard-library driver for the merged Minis iOS source. It imports the existing OpenStep project parser and calls `Project.inventory('Minis', 'Release')`. The supported closure is `MinisShare`, `AgentWidgetExtension`, `MinisFileProvider`, then `Minis`; tests and unattached source directories are not recursively compiled.

Actual builds execute `swiftc`, `clang`, and `clang++` directly on an arm64 iOS/iPadOS device. The driver never invokes `xcrun`, `xcodebuild`, package resolution, signing, installation, or Debian packaging. `tools/minis-device-build.py` is the separate orchestration entry point; `tools/minis-stage.py` consumes successful hash reports for staging/signing/packaging.

## Present readiness

The source driver is implemented. This checkout still lacks the prepared native/package caches, compiled resources, and device toolchain/SDK needed to build. Restoring the exact iSH source does not supply its native archives or generated headers. No successful iOS compile, link, install, or runtime test is claimed. This is a source-only delivery, not a ready-to-run one-click build or a prebuilt application.

A prepared cache is an independently reviewed dependency input. Its SHA-256 must be supplied explicitly. Verification establishes consistency with that reviewed manifest and current source bytes; it cannot establish that an untrusted producer really built a library from its claimed sources. Do not obtain the manifest and its trusted digest from an unreviewed producer and treat this as independent provenance. The driver additionally rejects application bundles, loose object/bitcode files, target Swift modules, archive members named after application sources, application entry symbols, and inappropriate Mach-O types/platforms. These checks are not a malicious-producer sandbox or proof against arbitrary renamed/obfuscated application code.

## Invocation

All paths below are illustrative device paths. Supply existing device executables, a complete device SDK, and a prepared cache. The build directory must not exist and must be outside both the source root and the cache manifest directory. The report must be outside the build directory and source root.

```sh
python3 tools/minis-compile.py \
  --root /work/Minis \
  --sdk /toolchains/iPhoneOS.sdk \
  --swiftc /toolchains/bin/swiftc \
  --clang /toolchains/bin/clang \
  --clangxx /toolchains/bin/clang++ \
  --cache /prepared/minis/cache.json \
  --cache-sha256 "$REVIEWED_CACHE_MANIFEST_SHA256" \
  --output /work-build/minis-001 \
  --report /work-build/minis-001-report.json
```

Add `--plan` to validate inputs and emit the actual compiler/linker argv without invoking a compiler or creating build products. Plans are portable, but still require all declared inputs and a compatible prepared manifest. A missing SDK/cache/source, hash mismatch, unsupported setting, or unsupported phase is a hard error with exit code 2. `--configuration` currently accepts only `Release`.

The main target and project reference `src/ios/Configs/ProviderCustomization.xcconfig`. Prepare it from the checked-in `.example`; an empty value is allowed. A missing referenced xcconfig is an error. `ANTHROPIC_OAUTH_IDENTIFIER_PROMPT` may be supplied through the environment; its value is not printed as an argument. The generated Swift file contains that value, so build output and its generated-source hashes are private build inputs.

## Compile and bundle behavior

For each target the driver emits one whole-module Swift object with `-parse-as-library -whole-module-optimization -emit-object`, emits its Swift module and Objective-C header, and imports the original `SWIFT_OBJC_BRIDGING_HEADER` when declared. It then compiles each target `.m`, `.mm`, `.c`, or C++ source separately, with language selection, ARC/weak flags for Objective-C, the declared C/C++ standards, conditions, header search paths, and access to the freshly emitted `Minis-Swift.h`. Source membership comes from the project graph; source directory scanning is used only for headers and hashing.

The link commands consume only these fresh application objects plus declared dependency archives/frameworks. The declared `libish_aot.a` is force-loaded. SDK frameworks/libraries, dependency link metadata, extension entry points, runpaths, and dynamic-framework embedding are represented in the command plan. Thin arm64 Mach-O and archive members must identify iOS device platform and a compatible minimum OS. Unsupported archive formats, LLVM bitcode members, universal binaries and simulator binaries fail closed; prepare selected device slices.

The two source-generating Xcode phases are implemented locally without modifying the imported source tree. Provider customization uses a correctly escaped Swift literal. For Release, the original Debug Skill phase explicitly emits an empty `#if DEBUG` stub; the driver reproduces that Release template. Debug builds and embedding Debug skill payloads are unsupported. Script body hashes are fixed so a changed or unknown source-generation phase cannot silently pass. The VAD strip-and-resign phase is deliberately deferred: this driver preserves verified framework bytes and reports an unsigned result.

Raw resources must exist in the source tree and are copied directly. Asset catalogs, storyboards, XIBs, string catalogs and localized strings require compiled resource cache entries. The driver checks complete source-hash maps, target compilation context and every output hash. It never copies uncompiled asset catalogs/storyboards/string catalogs into the product. Binary `Info.plist` files merge source plists, supported generated keys, asset partial plists and concrete target identity, executable, versions, device families and minimum OS. Extension products are freshly built and embedded in `Minis.app/PlugIns` after all link commands succeed.

## Prepared cache schema v1

The manifest is JSON. Paths for artifacts are relative to the manifest directory, cannot escape it, and cannot contain `..`. Source/build-recipe paths are relative to the merged repository root, or absolute paths for prepared dependency source checkouts. Native source roots must be under this repository's `deps/`. Application sources under `src/ios` cannot serve as dependency provenance.

This schematic is a schema example, not a working cache. Replace all placeholders with hashes of real inputs/outputs. Every project package product and every native/link alias must be supplied; transitive dependencies need records too.

```json
{
  "schemaVersion": 1,
  "configuration": "Release",
  "platform": "iphoneos",
  "architecture": "arm64",
  "projectSha256": "<sha256 of project.pbxproj>",
  "sdkSettingsSha256": "<sha256 of SDKSettings.plist>",
  "toolchain": {
    "swiftcSha256": "<sha256 of executable>",
    "clangSha256": "<sha256 of executable>",
    "clangxxSha256": "<sha256 of executable>"
  },
  "modules": [
    {
      "id": "ish",
      "kind": "native",
      "provides": ["library:ish", "library:ish_emu", "library:fakefs"],
      "dependencies": [],
      "sourceRoots": [{"path": "deps/ish", "sha256": "<tree hash>"}],
      "inputs": [{"path": "deps/build_ish.sh", "sha256": "<file hash>"}],
      "producer": {"argv": ["<reviewed build recipe and flags>"], "platform": "iphoneos"},
      "recipeSha256": "<sha256 of canonical producer JSON>",
      "includePaths": [{"path": "ish/include", "sha256": "<tree hash>"}],
      "frameworkPaths": [],
      "linkInputs": [
        {"path": "ish/libish.a", "sha256": "<file hash>", "kind": "archive"},
        {"path": "ish/libish_emu.a", "sha256": "<file hash>", "kind": "archive"},
        {"path": "ish/libfakefs.a", "sha256": "<file hash>", "kind": "archive"}
      ],
      "systemFrameworks": [],
      "systemLibraries": [],
      "packageBundles": []
    }
  ],
  "compiledResources": []
}
```

Per-module fields:

- `id`: unique dependency identifier. `dependencies` references module IDs and establishes a cycle-checked transitive closure.
- `kind`: `native` or `package`. `provides` maps `library:ish`, `library:ish_emu`, `library:fakefs`, `native:deps/libs/libish_aot.a`, `native:deps/frameworks/FFmpeg.xcframework`, other project native paths, or `package:<productName>` to one provider.
- `sourceRoots`: nonempty source-directory hash records. `inputs`: nonempty build-recipe/configuration input hash records. Native modules must hash their `deps/*.sh` build recipe, provide `producer`, and bind it using `recipeSha256`.
- `includePaths`: hashed directories for C headers, module maps, and prepared Swift modules. `frameworkPaths`: hashed directories containing selected frameworks. No cached target module named `Minis` or any of the three application extensions is permitted.
- `linkInputs`: nonempty hashed dependency inputs with `kind` equal to `archive`, `framework`, or `dylib`. Framework paths identify a selected `.framework`, not an XCFramework container. A dynamic framework/dylib requires `embed: true`; static inputs must not be embedded. Only archives contain cached object code, and only dependency code is allowed.
- `systemFrameworks`/`systemLibraries`: names present in the SDK, without arbitrary linker flag injection. `packageBundles`: hashed `.bundle` directories, including required package resources and their generated resource accessor's expected names.
- Package records additionally contain `package.referenceSha256` (hash of the canonical inventory package-reference dictionary), `package.revision` (40/64 lowercase hex), and, for remote packages, `package.repositoryURL` matching the project reference. Exact version requirements must match `package.version`. Local package records must hash their actual source package directory. Other version ranges and the full remote lock resolution must be reviewed while preparing the pinned manifest; the driver does not run a SwiftPM resolver or reconstruct the full package build graph.

Directory hash algorithm: ignore directories named `.git`; reject symlinks; enumerate regular files recursively; hash each file's bytes using SHA-256; sort `[relativePOSIXPath, fileSHA256]` pairs; serialize as UTF-8 JSON with sorted keys, `ensure_ascii=False`, and separators `(',', ':')`; SHA-256 those bytes. File hashes are simply SHA-256 of file bytes. Canonical dictionary/producer/context/reference hashes use the same JSON options. Empty directories and permission bits are not represented. Changing directory contents invalidates the hash.

The SDK settings hash and executable hashes are required bindings, not a complete attestation of all SDK/overlay/toolchain support files. Use an independently reviewed, immutable SDK/toolchain installation. The Swift compiler itself rejects incompatible cached Swift modules; compiler executable hashes are also pinned.

## Compiled resource records

Provide exactly one `compiledResources` entry for every target with compiled resources:

```json
{
  "target": "MinisShare",
  "inputs": {
    "src/ios/ShareExtension/MainInterface.storyboard": "<current file hash>"
  },
  "contextSha256": "<canonical resource_context(target, settings) hash>",
  "producer": {"tool": "<reviewed compatible resource compiler>", "version": "<version>"},
  "outputs": [
    {"path": "resources/MinisShare/MainInterface.storyboardc", "sha256": "<tree hash>", "destination": "MainInterface.storyboardc"}
  ],
  "generatedSwiftSources": [],
  "partialInfoPlists": []
}
```

`inputs` must be exactly the complete project compiled-resource input map for that target, including both asset catalogs where present and every localized `.strings` input. Each input is a real repository-relative file/tree with its current hash. `resource_context` is exported by the driver: it includes target, Release configuration, iphoneos platform, deployment target, device family, product module name, and asset-catalog settings. Hash this dictionary canonically.

All `outputs`, `generatedSwiftSources`, and `partialInfoPlists` have artifact `path` and `sha256`. Outputs also have safe bundle-relative `destination`; they cannot replace identity, code, `Frameworks`, `PlugIns` or signatures. The cache must provide `Assets.car`, compiled interface products, and localized strings for every catalog locale. An app icon asset cache must include a partial plist containing `CFBundleIcons`. Resource-generated Swift declarations, when used, are compiled as source in the target; compiled application objects are forbidden. Cached `.bundle` dependency resources belong to their module, not the target compiled-resource input map.

## Output report contract

Reports are replaced atomically. A prior success is cleared before validation. Planning sets `status: "plan-only"`, `buildAttempted: false`, `compilationSucceeded: false`, `outputs: []`. Failures set `status: "failed"`, preserve whether execution was attempted, set `compilationSucceeded: false`, clear outputs, and provide `error`. Partial files from a failed execution remain in its unique build directory for diagnostics and must never be packaged.

Only after every command succeeds, required outputs exist, generated Mach-O files validate, extensions embed, and input hashes still match does the report set:

```json
{
  "schemaVersion": 1,
  "status": "compiled-unsigned",
  "buildAttempted": true,
  "compilationSucceeded": true,
  "built": true,
  "signed": false,
  "app": "<absolute output>/products/Minis.app",
  "appPath": "<absolute output>/products/Minis.app",
  "sourceInputs": [{"path": "<repository relative regular file>", "sha256": "<hash>"}],
  "outputs": [{"path": "<absolute app file>", "sha256": "<hash>"}]
}
```

`sourceInputs` expands source and dependency input trees into individual files under the merged root, including the driver and preflight parser; external immutable inputs additionally remain recorded in `inputHashes`. `outputs` covers every regular file in the final app, including all framework/extension/resource files. Plans also contain exact commands, target/source counts, generated source hashes and copy destinations. The report is a local integrity record, not a cryptographic statement from the compiler or a substitute for actual device tests.

## Deliberate unsupported behavior

Only this Release/iphoneos/arm64 target closure is supported. Unknown build settings, phases/scripts, xcconfig syntax, cyclic/unresolved build variables, unimplemented per-file flags, non-device slices, custom copy destinations and custom product names abort. Conditional selectors support sdk/arch/config matching; build-variable modifiers and complex xcconfig constructs do not. The implementation handles a reviewed subset of Xcode settings and is not a general Xcode replacement.

The driver does not build SDK packages, resolve/download packages, run build-tool plugins, compile Metal/Core Data resources, produce dSYMs, strip frameworks, embed older-platform Swift back-deployment libraries automatically, or sign/install/package. This project's minimum iOS versions are 16.0/16.2; any compiler requiring additional runtime support must have that support represented in the reviewed dependency cache. A changed graph or new setting must be implemented or explicitly rejected before it can build.

Portable validation uses `python3 -m unittest discover -s tools/minis-compile-tests -v`. These fixture tests exercise argv planning and fail-closed validation without substituting a fake successful compiler or claiming an actual iOS build.
