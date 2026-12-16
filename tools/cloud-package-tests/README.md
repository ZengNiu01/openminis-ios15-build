# Cloud package entry and validation

Production entry: `scripts/cloud-package.py` (Python 3.9+ on macOS; tested here with Python 3.12). No existing tool, PBX project or workflow is changed. No build, install, uicache, launchctl or service execution occurs. Maintainer scripts are packaged and parsed with `/bin/sh -n` only. The reference-only `DevKit/Apelin/Scripts/package-deb.sh` is never invoked.

## Coordinator interface

Invoke only after **both** xcodebuild commands have exited zero, with separate device build-product directories. Never point at simulator products or an upstream Apelin.app.

```sh
python3 scripts/cloud-package.py \
  --app-products "$APP_DERIVED/Build/Products/Release-iphoneos" \
  --engine-products "$ENGINE_DERIVED/Build/Products/Release-iphoneos" \
  --app-xcresult "$APP_RESULT" \
  --engine-xcresult "$ENGINE_RESULT" \
  --bootstrap both --version "$VERSION" --output "$OUT/packages"
```

`--bootstrap` accepts `rootless`, `roothide`, `both`. Default format is `deb`. An absent or pre-created **empty** output directory is accepted; nonempty output is rejected. Both mode prepares and verifies both packages before publishing the output directory. Errors publish neither package. Reports and DEBs sit directly in the specified output directory. Per-flavor reports use `cloud-package-rootless-report.json` and `cloud-package-roothide-report.json`; aggregate report is `cloud-package-report.json`.

`--app-products-dir` and `--engine-products-dir` are aliases. Xcode 16+ xcresult evidence uses `xcrun xcresulttool get build-results --path ...`, requiring `status=succeeded` and `errorCount=0`. Xcresult flags are optional for coordinators already gating on exit status; omitted evidence is explicitly marked unverified in the report. Xcresult is a separate, hash-recorded local build record, not a cryptographic binding of every product to a trusted builder. Product bytes are recorded before packaging and rechecked before publication. This is not publisher authentication.

## Product and runtime scope

App product must be `Minis.app`, executable `Minis`, ID `com.openminis.app`, with exactly:

- `MinisShare.appex`, executable `MinisShare`, ID `com.openminis.app.ShareExtension`.
- `AgentWidgetExtension.appex`, executable `AgentWidgetExtension`, ID `com.openminis.app.AgentWidget`.
- `MinisFileProvider.appex`, executable `MinisFileProvider`, ID `com.openminis.app.FileProvider`.

Extension version/build must match the app. Unreviewed nested apps, additional executable images, symlinks and special files fail closed. App frameworks must declare identity/executable and contain real dylib images. All discovered app Mach-O images are parsed; PE/ELF/simulator/header-only placeholders cannot substitute required products.

The engine product directory must directly hold six Xcode products: `apelind`, `apelin-environment`, `apelin-build`, `apelin-agent`, `apelin-diagnostics`, `apelin-log-reader`. The `apelind` product is intentionally installed as `usr/libexec/minis-devkitd`; workers install in `usr/libexec/minis-devkit/`. Every root-level worker `.bundle`, `.framework` and `.dylib` in that directory is copied, not just the six executables. `kwwk_KWWKAI.bundle/Info.plist` is mandatory.

Swift back-deployment libraries may be provided with `--swift-runtime-dir /explicit/iphoneos/runtime`; every `.dylib` in it is copied and parsed. That directory must include `libswiftCompatibilitySpan.dylib` with `/usr/lib/swift/libswiftCompatibilitySpan.dylib` install name. Names must not conflict with engine directory libraries. Without this flag, the selected Xcode toolchain is obtained via `xcrun --sdk iphoneos --find swiftc`; exactly one `lib/swift-*/iphoneos/libswiftCompatibilitySpan.dylib` is required and copied. No runtime is downloaded and no arbitrary filesystem library is guessed. Other worker dylibs belong explicitly in the engine product directory or provided runtime directory.

All worker bundles and runtime libraries are signed/copied as part of the payload, and unresolved non-system strong dylib dependencies fail. This does not statically prove arbitrary Bundle.module names, dlopen paths, application resource semantics or system symbol availability; an Xcode product already missing such resources must be fixed in its build phase. The known required worker bundle is checked explicitly.

Repository dependencies, all required from the same source checkout as the script:

- `tools/devkit-dyld.py`: portable Mach-O parser and installed path closure audit.
- `Packaging/MinisDevKit/profiles.json`: reviewed package, worker, namespace and bootstrap contract.
- `Packaging/MinisDevKit/Minis.entitlements`, `Daemon.entitlements`, `postinst`, `prerm`, `postrm`.
- Three entitlement files under `src/ios/{ShareExtension,AgentWidget,FileProvider}`.
- `DevKit/Apelin/Packaging/Workers/*.entitlements`, `Packaging/dev.openminis.devkitd.plist`, `Packaging/profile.d/dev.openminis.devkit.sh`.
- Entire manifested extension trees under `DevKit/Apelin/Extensions/Development`, preserving supporting source/templates/stubs/resources.

The original source checkout must therefore remain available while using a separate cloud Xcode project copy/build tree. `ROOT` is resolved from this script's parent, not the current working directory. No standalone-copy claim is made for the Python script.

## Signing, paths, archives

Native tools: `ldid`, `dpkg-deb` (including `--root-owner-group`, `--fsys-tarfile` and `--ctrl-tarfile`), `/bin/sh`, and Xcode `xcrun`. Install these in the cloud runner before packaging. This script performs no package-manager installs.

Each required image must be a thin arm64/arm64e iPhoneOS Mach-O with bounded load commands, iOS minimum <=16.0 and an executable `__TEXT` segment. Framework/runtime dylibs require `MH_DYLIB`. Fat binaries and simulator products are rejected instead of silently selecting a slice. Debian architecture distinguishes bootstrap compatibility, not an assertion that every image uses arm64e CPU subtype.

Every nested image is signed before its containing app executable. App, appex, daemon and workers use the repository-specific entitlement plists; libraries use an empty entitlement dictionary. `ldid -e` is compared exactly after each signature and again after the whole signing pass. Signature/AMFI acceptance is not established by entitlement readback. No release stripping or install-name rewriting occurs.

Rootless uses `/var/jb` and `iphoneos-arm64`; RootHide uses an empty package prefix and `iphoneos-arm64e`. No random jbroot/preboot root is discovered or embedded. `libvroot`, random physical bootstrap paths and rootless rpaths in RootHide are rejected. Launch plist preserves its source fields and replaces only `@PREFIX@`; maintainers preserve the original bytes apart from that substitution. The existing maintainers retain app/user data. Installer tools are not executed.

Final dyld audit covers installed app/extensions/daemon/workers/runtime libraries. A real DEB is created with root-owned archive metadata, then inspected for exact Package/Version/Architecture. Its actual data tar is read with `dpkg-deb --fsys-tarfile` and Python tarfile: every regular-file SHA-256 must match the complete staged payload. Duplicate, symlink, special or escaping members fail. Reading does not restore timestamps, ownership or permissions onto the host; this avoids mount `Cannot utime` errors without skipping any file or changing DEB bytes.

## App-only unsigned artifact

```sh
python3 scripts/cloud-package.py --format unsigned-app-tar \
  --app-products "$APP_DERIVED/Build/Products/Release-iphoneos" \
  --app-xcresult "$APP_RESULT" --version "$VERSION" \
  --output "$OUT/unsigned-app"
```

This mode accepts only app inputs (no bootstrap/engine/runtime flags), removes `_CodeSignature` directories and provisioning profiles, removes embedded Mach-O signatures with macOS `codesign --remove-signature` when present, and audits the complete app before emitting `Minis-<version>-unsigned-app.tar.gz`. It is an inspection artifact without a daemon, not a signed installable package. No fallback from failed DEB signing to unsigned output occurs.

## Local validation and limits

```sh
python3 -m unittest discover -s tools/cloud-package-tests -v
```

14 tests passed on Linux with real `dpkg-deb`. Structural Mach-O fixtures and in-memory ldid entitlement simulation are explicitly mocks: they do not establish Xcode compilation, real code signing, device dyld, XPC, Irisin, AMFI, service registration or device behavior. Tests generate actual Debian archives for both layouts, read actual data/control tar members, verify maintained scripts byte-for-byte, worker resource/runtime copies, launch paths, output publication atomicity and failure cases. Production entry refuses Linux. Real macOS build, real ldid signatures and xcresult schema on the selected runner remain to be exercised in GitHub Actions. No production DEB or successful macOS build is claimed by these local tests.
