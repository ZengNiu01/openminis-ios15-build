# Minis merged source → Apelin device build

> **Historical preflight inventory reference.** Actual compile/link/stage drivers have since been added. `scripts/apelin-build.sh` now invokes `build-apelin.sh --device-build`; `--check` and the legacy `--build` still refer to the conservative preflight below. The current entry and remaining cache/resource blockers are documented in `DEVICE-BUILD.zh-CN.md`, `DEVICE-DRIVER.md`, `DEVKIT-BUILD.md` and `NATIVE-DEPS.md`. This document's original implementation-status statements describe the earlier preflight milestone, not the new source drivers.

## Historical status: executable preflight only, **not build-ready**

This source import adapter targets the actual `src/ios/Minis.xcodeproj/project.pbxproj`, not a sample app. **There is no completed device compilation driver in this revision.** `--check`, `--build`, and Apelin Build exit **2**, publish **no `.deb`**, and never pretend the source has compiled. Importing source successfully is not building it. A successful `--plan` means only that the Xcode target inventory was readable.

No Mac, `xcodebuild`, `xcrun`, SDK download, toolchain download, automatic package installation, network fetch or huge native build is invoked by these scripts. Python 3.9+ and an actual device-native Swift/C-family toolchain must be supplied through the device bootstrap/Apelin environment. This Linux test environment is not an iOS build environment.

## Import and inspect

Import the **whole merged source root**, including `src`, `deps`, `DevKit`, `tools`, `scripts`, this document and the root manifest, into an Apelin workspace. Do not import just `src/ios`. The manifest uses the upstream external-workspace contract, not a fabricated template/environment binding. If adding files to an already-created workspace, preserve its existing `projectID`, `kind` and `buildSystem`; add the `external` member rather than overwriting the workspace identity.

```sh
sh build-apelin.sh --plan                       # inventory only; may exit 0
sh build-apelin.sh --check                      # reports blockers; exits 2
sh build-apelin.sh --check --json                # JSON stdout; exits 2
sh build-apelin.sh --check --json --report /tmp/minis-preflight.json
sh build-apelin.sh --configuration Debug --check
python3 -m unittest discover -s tools/apelin-tests -v
```

`--report` writes JSON atomically at the caller-selected path. No file is written by default. Do not use `--report` to overwrite source files. JSON has `adapterStatus: "preflight-only"`, `buildReady: false`, `buildAttempted: false`, `artifactsProduced: []`, a project SHA256, complete target inventory, raw settings, source/resource/copy/framework membership, package references, checks and unfinished stages. `observed` is a narrow observation (file/tool presence or a structural check), **not capability validation**; `unverified`, `blocked` and `unfinished` remain distinct. `--version` checks do not prove a compiler can compile/link/execute the app.

The manifest-driven inputs and unfinished-stage list are in `tools/apelin-build-manifest.json`. Python uses only the standard library. Shell wrappers propagate the Python exit status; missing Python also exits nonzero.

## What the inventory correctly includes

The OpenStep parser reads real PBX objects rather than searching comments. It walks explicit target dependencies **and embedded target products**, giving:

1. `MinisShare` (4 source entries at this checkpoint)
2. `AgentWidgetExtension` (4)
3. `MinisFileProvider` (6)
4. `Minis` (692 in the last validated merged-source checkpoint; initially 690 before the additional integration files)

Counts describe the current merged project, not a promise for later revisions. The main closure excludes `MinisTests`, `MinisUITests`, `MinisTestHost`, and does not compile extension entry points into the main app. Only synchronized directories actually attached to a target are walked. `DevelopmentKit` membership excludes `Tests`, `README.md` and `Minis-Jailbreak.entitlements` as declared by its target exception set. The new local `ApelinKit` package products `ApelinCore`/`ApelinProtocol` are recorded, not silently flattened into the app's Swift source list. Variant-group localization paths, per-build-file flags, embed destinations and shell phases are retained.

The inventory is **not a complete Xcode build-setting evaluator**: target settings overlay raw project settings; xcconfig includes, inherited/conditional settings, nontrivial synchronized exception flags and platform filters need evaluation by a future driver. Unsupported synchronized overrides are reported as blockers. Resource classification inside synchronized groups is conservative. These limitations cannot produce `buildReady=true`.

## Apelin external protocol

The reference is upstream Apelin **v0.4.12**, commit `768c3a2839db2c2a87759e1b768a3d2e17efc4f3`, specifically:

- `Packages/ApelinKit/Sources/ApelinProject/Project/ExternalBuild.swift`
- `Packages/ApelinKit/Sources/ApelinBuild/Pipeline/ExternalBuild.swift`
- `Packages/ApelinKit/Sources/ApelinProtocol/Development/DevelopmentEnvironment.swift`
- Prior simple-app reference: `wanwan-register-ios-1.2.2/docs/APELIN.md` and its `scripts/apelin-build.sh`; that Objective-C-only pipeline is **not sufficient** for full Minis.

The root `apelin-project.json` declares `kind: workspace`, `buildSystem: external`, script `scripts/apelin-build.sh`, interpreter `sh`. Apelin prepares toolchain-first PATH, SDKROOT, its deployment default and these script inputs:

`APELIN_PROJECT_ROOT`, `APELIN_PACKAGE_DIR`, `APELIN_BOOTSTRAP`, `APELIN_ARCHITECTURE`, `APELIN_BUILD_ID`, `APELIN_PREFIX`, `APELIN_CONFIGURATION`, `TMPDIR`.

The preflight requires existing writable absolute package/temp directories, this source root as the project root, package output outside the source root, `debug|release`, and exactly one of:

| Bootstrap | Package architecture | Install prefix |
|---|---|---|
| rootless | `iphoneos-arm64` | `/var/jb` |
| roothide | `iphoneos-arm64e` | empty, but variable must exist |

Package architecture is Debian metadata, **not an instruction to compile arm64e-only**. Future compilation should target compatible iOS-device `arm64`. Refuse any existing `.deb` entry rather than consume stale output. A completed driver must sign/package successfully and atomically publish exactly **one regular `.deb`** into Apelin's fresh per-build folder; upstream rejects zero, multiple or nonregular entries. This revision deliberately returns failure before writing any package. It never copies an existing app/IPA and calls that a source build. An IPA, if later implemented for another distribution route, is not a substitute for Apelin's required `.deb`.

## Complete source-build strategy still to implement

### 1. Reproducible environment and dependency cache

Bind a legitimate compatible **iPhoneOS** SDK and actual on-device Swift compiler/C-family compiler/linker; SDKROOT must not be a simulator or macOS SDK. Probe SwiftUI/Foundation imports, Objective-C interoperability, C++, bridging-header generation, arm64 Mach-O linking and compiler execution on device. Compiler version and Swift language mode are different: the main target currently uses Swift language mode **5.0**; the code/toolchain and transitive packages may require a Swift 6-capable compiler. Do not infer an iOS 26 SDK/device requirement from test targets, or infer SDK sufficiency merely from deployment settings. The main deployment setting is 16.0, Widget 16.2; the actual user's device OS is unknown and must be queried/verified separately.

Prepare and validate native inputs listed in the manifest: iSH `libish`, `libish_emu`, `libfakefs`, force-loaded `libish_aot`, generated iSH headers/configuration, guest VDSO ELF, fakefs Alpine ZIP, patched FFmpeg framework headers and six dylib frameworks, and the rclone iOS-device arm64 XCFramework slice. Check every archive member's platform/architecture/minOS, dylib dependencies/install names and all transitive libraries. The preflight checks archive/Mach-O magic and XCFramework device-slice metadata only; it does not claim ABI validity. Rootfs ZIP must contain `alpine-rootfs/meta.db` and `alpine-rootfs/data/`, not a raw Alpine minirootfs, and must have safe member paths; SQLite contents/guest executables/provenance still require validation.

The original `deps/build_*.sh` scripts use Mac/Xcode tools. **Do not invoke them unchanged on iOS or claim the Mac is eliminated by a wrapper.** Either port each producer to device-native toolchain inputs (including guest cross tools and rootfs fakefsify) or allow prepared, provenance-checked native dependency caches. FFmpeg must preserve the patched fftools API and intended LGPL/LAME/Metal feature configuration; missing LAME must not silently drop MP3 capability. Shipping a final prebuilt Minis executable is not an acceptable source-build cache.

### 2. Swift packages and engine graph

Pin and resolve the whole graph, including `SwiftAnthropic`, `swift-cmark` products, `SwiftMath`, RealTimeCutVAD binary/source targets and local `DevKit/Apelin/Packages/ApelinKit` dependencies (including local sibling packages and remote libgit2/libarchive dependencies). An app `Package.resolved`, all source checkouts/artifacts, transitive pins and checksums are needed for reliable offline device builds. Merely vendoring the Apelin repository or finding `Package.swift` is insufficient. Use target/product dependency semantics, module maps, per-target defines/search paths, source exclusions, binary **device** slices and generated SwiftPM resource accessors/bundles. Do not concatenate every package Swift file or tests.

### 3. Generated sources and mixed-language order

Generate ProviderCustomization and DebugSkill outputs in a build staging directory, substituting source membership there; do not mutate source or trust stale generated files. Preserve optional customization behavior without inventing a secret. Compile each package module in dependency order. For each app/extension target:

1. Build/import the correct C headers/modules and bridging header (not other targets' headers).
2. Run `swiftc` over **that target's** Swift files with its language mode, SDK, target triple, conditions, module/search paths and `-import-objc-header`. Emit the Swift module, Swift objects and `-emit-objc-header-path <derived>/Minis-Swift.h` for the main module.
3. Compile Objective-C/Objective-C++ sources with `clang`/`clang++`, ARC/C++ standards/per-file flags from settings and the generated-header directory. `ISHKernel.m`, Weather and other offloads import `Minis-Swift.h`; compiling all Objective-C first is incorrect. Swift imports declarations from the bridging header, not compiled ObjC objects, so this ordering is possible; any real header cycles must be resolved explicitly, never by an empty fake header.
4. Link native objects, Swift objects and package products with correct Swift runtime/autolink handling, `-ObjC` where needed, system libs, `-force_load libish_aot.a`, C++ runtime, rpaths and device framework slices. Preserve extension entry points and `-application-extension` rules. Validate load commands; embed/sign dynamic frameworks but do not embed static archives as dylibs.

### 4. Resources, signing and one-package publication

Provide tested device-native equivalents for asset catalogs, generated asset symbols, storyboards, strings catalogs/localization and Info.plist generation/merging, **or** permit compatible compiled resource caches tied to exact source/tool versions. A raw `.xcassets`, `.storyboard` or `.xcstrings` copy is not equivalent to Xcode compilation. Keep folder resources (`default_mount`, AOJITRestore, RootfsPatch.bundle, KaTeX, AlternateIcons), fakefs ZIP, dictionaries and package bundle paths intact; do not flatten them. Reproduce and validate the explicit copy/embed phases.

Validate final bundle identifiers, app-group/keychain/team entitlements and extension relationships for the intended install route. No automatic privilege escalation, arbitrary entitlement expansion or assumption that ldid alone grants runtime permissions. Sign nested binaries/frameworks/extensions before the app, extract/verify the result, stage the actual app plus separately declared service/worker payload where applicable, write Debian control metadata matching bootstrap, and verify the resulting one `.deb`. Keep old outputs distinguishable; only a successful current build may publish a new artifact.

## Engine/runtime coordination (handled separately)

Vendor root: `DevKit/Apelin`. Source namespace is **`dev.openminis.devkit`**, root service `dev.openminis.devkit.service`, daemon `minis-devkitd`, workers `/usr/libexec/minis-devkit/*`, data `/usr/share/minis-devkit`, `/usr/lib/minis-devkit`, `/var/lib/minis-devkit`, app client `/Applications/Minis.app/Minis`. Do not blindly rewrite historical `Apelin.app` strings: inspect whether each is a runtime path, upstream metadata, fixture, documentation or compatibility reference. The adapter does not modify vendor/runtime/project sources. The final runtime package profile, root service build/install and real-device approval/entitlement behavior are separate integration work and are **not proven by preflight**.

## Acceptance before changing the status

All unfinished stages in the manifest must be implemented and tested. Run device-native compiler probes, build the entire merged app and all three extensions from source, validate native/cache provenance and resource correctness, verify signatures and package contents, then test installation/launch, iSH, FFmpeg/rclone and DevKit operations on the actual supported device. Until that happens, keep `preflight-only`, nonzero `--build` and an empty artifact list. Python static/fixture tests establish preflight behavior only; they are not an iOS compilation test.
