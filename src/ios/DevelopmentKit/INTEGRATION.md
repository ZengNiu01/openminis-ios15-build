# DevelopmentKit phase-1 integration checkpoint

This is source integration, **not a build-tested/device-tested release**. Only `src/ios/DevelopmentKit/` was written by this implementation. No network request, daemon launch, install, respring or device action was performed here. A timed-out device question is not evidence of a target device.

## Main integration contract

- Include `DevelopmentKit/DevOffload.h` in the app bridging header / ISHKernel integration and call **`dev_offload_register()` once**, alongside other offloads. The compatibility symbol `minis_dev_offload_register()` also exists; do not call both. Implementation is `MinisDevOffload.m`; do not expect a `DevOffload.m`.
- Compile the top-level Swift, `.m` and **`DevelopmentInputScope.c`** files and `Upstream/*.swift` into Minis. `DevOffload.h` exposes the C helper to Swift through the existing bridging header. Exclude **all `DevelopmentKit/Tests` files** from the application target.
- Link local Swift Package products **ApelinCore** and **ApelinProtocol** from `DevKit/Apelin/Packages/ApelinKit`. The vendor manifest has other package dependencies; selecting only these products does not guarantee SwiftPM skips dependency resolution. No duplicate transport/shared source from the full engine should also be compiled into the app.
- Add `$(SRCROOT)/DevelopmentKit/Upstream/XPCShim` to `SWIFT_INCLUDE_PATHS` (assuming SRCROOT is src/ios), so `import CAppXPC` resolves. This C shim avoids direct Swift XPC constant overlay linkage. Header search path for DevelopmentKit alone is **not enough**.
- A settings navigation destination is `DevelopmentCenterView()`. No caller-supplied service object is needed. The toggle uses UserDefaults key **`developmentKit.cliEnabled`**, default **false**. Do not expose that key through minis-config, auto-enable it, or approve it through agent JSON.
- Generated Objective-C names: `MinisDevBridge`, selector **`beginWithOperation:json:inputPath:fsContext:completion:`**, return type `MinisDevRequest`; `-[MinisDevRequest expire]`. `inputPath` is nullable NSString, `fsContext` is uint64_t captured on the original guest handler thread. The old inputFD selector is removed. Both classes/methods used by ObjC are public.
- Application/client entitlement: **`dev.openminis.devkit.client`**. Mach service: **`dev.openminis.devkit.service`**. `Upstream/AppProtocol.swift` allows only **`/Applications/Minis.app/Minis`**, relative to the bootstrap install root. Never authorize an arbitrary data-container path or remove upstream peer checks to make a simulator work.
- Isolated engine packaging, workers, launchd registration, entitlements, root service checks, development extension resources and root installation bridge remain required. No fallback to installed original Apelin exists. Main owns isolation of `/usr/share/apelin`, `/usr/lib/apelin`, `/var/lib/apelin` throughout the vendor tree; app copies contain no such fixed paths.

## Exact runtime source files

- `DevelopmentKit/DevOffload.h`
- `DevelopmentKit/MinisDevOffload.h`
- `DevelopmentKit/MinisDevOffload.m`
- `DevelopmentKit/MinisDevBridge.swift`
- `DevelopmentKit/DevelopmentSessionInput.swift`
- `DevelopmentKit/DevelopmentInputScope.h`
- `DevelopmentKit/DevelopmentInputScope.c`
- `DevelopmentKit/DevelopmentOperations.swift`
- `DevelopmentKit/DevelopmentRuntime.swift`
- `DevelopmentKit/DevelopmentApprovalGate.swift`
- `DevelopmentKit/DevelopmentProjectFiles.swift`
- `DevelopmentKit/DevelopmentCenterView.swift`
- `DevelopmentKit/Upstream/DaemonClient.swift`
- `DevelopmentKit/Upstream/AppProtocol.swift`
- `DevelopmentKit/Upstream/AppXPC.swift`
- `DevelopmentKit/Upstream/XPCEnvelope.swift`
- `DevelopmentKit/Upstream/RoothideRoot.swift`
- `DevelopmentKit/Upstream/XPCShim/module.modulemap`
- `DevelopmentKit/Upstream/XPCShim/shim.h`
- `DevelopmentKit/Upstream/LICENSE.Apelin`

New Minis files carry GPL-3.0-or-later identifiers. Copied Apelin transport/helpers retain MIT attribution; full original MIT license (2026 OwnGoal Studio) is included. Client changes beyond namespace/path substitution: a live request permit guards actual XPC enqueue, and transport timeouts/connection failures no longer tell callers to blindly retry. Keep these guards when refreshing upstream. No regenerate/copy script that overwrites these guards is shipped.

Tests, not app sources:

- `DevelopmentKit/Tests/check_source.py`
- `DevelopmentKit/Tests/test_routed_input.py`
- `DevelopmentKit/Tests/DevelopmentProtocolFixtureTests.swift`

## CLI and operation list

```
minis-dev schema [operation] [--compact]
minis-dev call <operation> --json '<object>' [--input <guest-file>] [--compact] [-q]
```

`schema` works while CLI is disabled. Actual calls require the UI toggle. Unknown flags (including `--yes`), duplicate JSON/input flags, unknown operations, unknown top-level request fields and host-only approval fields fail closed. Examples are encoded from actual upstream request types, not manually invented Codable enum payloads. `schema` also returns allowed keys and protocol-source document paths.

25 service operations:

1. `hello`
2. `toolchainStatus`
3. `toolchainSetup`
4. `toolchainSelfTest`
5. `sdkList`
6. `sdkImport`
7. `environmentAttach`
8. `environmentCancel`
9. `extensionList`
10. `projectCreate`
11. `projectCheck`
12. `buildStart`
13. `buildAttach`
14. `buildCancel`
15. `installPackage`
16. `installationList`
17. `respring`
18. `confirmLoaded`
19. `confirmLoadedAttach`
20. `confirmLoadedCancel`
21. `logStream`
22. `crashList`
23. `crashOpen`
24. `crashSymbolicate`
25. `transferImport`

Three local scoped operations: `projectFileList`, `projectFileRead`, `projectFileWrite`. The generic names `cancel`, `import`, `sdk-list` are documentation categories, not aliases: use the exact operation names above. Build/install tasks attach with `buildAttach`; toolchain/self-test/SDK/transfer tasks use `environmentAttach`; load checks use `confirmLoadedAttach`. A task handle or successful attach response is not proof the task succeeded; inspect its terminal state/events.

Examples:

```sh
minis-dev schema projectCreate
minis-dev call hello --json '{}'
minis-dev call extensionList --json '{}'
minis-dev call projectCreate --json '{"templateID":"<real template ID>","name":"Example","values":{}}'
minis-dev call projectFileWrite --json '{"projectName":"Example","projectID":"<returned project ID>","path":"Sources/Tweak.m","text":"// plugin source\n"}'
minis-dev call projectCheck --json '{"projectID":"<returned project ID>"}'
minis-dev call buildStart --json '{"projectID":"<returned project ID>","configuration":"debug"}'
minis-dev call buildAttach --json '{"taskID":"<returned task ID>","afterSeq":0,"waitMilliseconds":1000}'
minis-dev call installPackage --json '{"artifactID":"<artifact event ID>","digest":"<artifact event digest>"}'
minis-dev call installationList --json '{}'
```

## Approval and failure semantics

- Fresh foreground UIKit confirmation, 30-second expiry, no semaphore/main-thread wait: every `toolchainSetup`, `toolchainSelfTest`, `sdkImport`, `transferImport`, `projectCreate`, `buildStart`, `installPackage`, `respring`; also `confirmLoaded` with `trigger=respring`. Backgrounding cancels the prompt. Concurrent prompts fail `confirmation_busy`; no implicit queue later carries out a mutation. Payloads above 16 KiB are refused rather than silently truncated in an approval.
- BuildStart first performs a fresh service projectCheck, requires `passed` and a build-description digest, presents the digest, and forwards it as `approvedBuildDigest`. Callers cannot supply that field. The build worker must refuse changed descriptions. Install approval is separate and bound to artifactID/digest; upstream private staging, root checks, peer authentication, digest validation and approvals are not modified or bypassed. App XPC is upstream's `.app` caller, not an agent worker session; thus a fresh native build approval is necessary even though upstream agent-only approval policy would otherwise not apply.
- A request ticket has a 110-second monotonic lifetime. Native handler rejects main-thread invocation and waits off-main up to 125 seconds. Expiry and actual XPC enqueue share a lock. Expired, rejected, disabled, or background-cancelled pending work cannot later submit a mutation. Local bounded file I/O holds its permit until completion, so timeout cannot return first and then execute a queued write.
- XPC cannot revoke an operation already delivered to the daemon. A lost/timed-out reply **after a mutation was submitted** is explicitly **`outcome_unknown`**, not a safe cancellation or success. Do not automatically retry; reconcile task/status/install records. This honest limitation is unavoidable without an upstream transaction/cancellation protocol. Respring may kill the app before a reply.
- Responses use `{ok,tool,request_id,data|error,timestamp}`. Errors preserve upstream code/message/reason; native errors retain NSError domain/code. `-q` strips successful data only, never the error envelope. Exit 0 success; 2 bad request; 124 pre-submit/confirmation timeout; 125 user rejection; 126 disabled; 75 outcome unknown; otherwise 1.

## File safety and development workflow

- Project root is `DataFolder(home: RoothideRoot.mobileHome(for: Bundle.main.bundlePath)).projects` layout, i.e. mobile's `Documents/dev.openminis.devkit/Projects`, never the app's sandbox HOME. Actual implementation opens exactly those components. It also checks the isolated service hello/bootstrap before access.
- Require existing `projectName` **and** matching `projectID` from bounded `apelin-project.json`; no arbitrary root/path parameter. First read/list/write prompts for a ten-minute in-memory grant keyed by **caller chat sid + fs_context + projectName + projectID**. Another chat cannot inherit it; the manual UI has its own stable local-user identity. Confirmation displays the issuing chat. Context 0/unknown CLI callers are denied, not granted a global identity. Disabling CLI revokes grants. Manifest edits preserve projectID and prompt separately with complete content/hash.
- Walk with `openat`, `O_NOFOLLOW`, `O_DIRECTORY`, `O_NONBLOCK`, `O_CLOEXEC`; check opened descriptor location using Darwin `F_GETPATH`. Reject traversal, absolute/empty/dot components, `.git`, NUL, backslashes, symlinks, special files and multi-link regular files. File read/write max 1 MiB; one-directory list max 500 entries, explicitly truncated. Writes create bounded subdirectories then commit via exclusive temp file, fsync, renameat; no raw host-root access.
- `--input` is optional read-only import support. The guest handler captures `noff_current_fs_context()` BEFORE any dispatch; the immutable ticket resolves its sid through `MinisFsRouter.shared.sid(for:)`. `DevelopmentSessionInput` resolves only that sid's workspace/attachments through `hostURL(forGuest:sid:)`. These router APIs are synchronous NSLock-backed methods, not main-actor calls; there is no main-queue wait. Inputs are opened asynchronously below canonical app **Library/MinisChat/minis/<sid>**, using the production portable `DevelopmentInputScope.c` component-by-component O_NOFOLLOW opener. Guest argv and already-translated host argv are supported, with /var versus /private/var alias normalization. No Documents/fakefs fallback or arbitrary host path is accepted. Single-link regular file <=2 GiB; imports must reference descriptor slot index 0. Context 0/unknown CLI callers are denied (schema remains available). No arbitrary copy-out/host write API; source I/O uses scoped JSON text/base64.
- CrashOpen reads only the descriptor the service returns, max 1 MiB, into UTF-8/base64; larger reports fail rather than unbounded-read. Logs/crashes/results are marked untrusted data in the UI. History is in-memory (50 request summaries), result preview max 128 KiB; it is not a persistent audit subsystem.

## Validation and remaining limitations

Executed offline:

```
python3 src/ios/DevelopmentKit/Tests/check_source.py DevKit/Apelin
```

Eight static tests pass: transport isolation/client identity; actual request names and fields; sensitive-operation exclusion; opt-in/root confirmation coverage; expired dispatch permit/main-thread wait exclusion; scoped file bounds/identity; issuing router-context capture; caller-scoped project grants. Also executed `python3 src/ios/DevelopmentKit/Tests/test_routed_input.py`: **seven behavior tests pass**, compiling and calling the production C matcher/opener with real temporary session trees. They cover guest and pretranslated paths, both /var-/private/var alias directions, 80 concurrent context-routed opens, cross-chat rejection, fakefs-shadow rejection/no fallback when real file is missing, unknown/context0 denial, link/directory/oversize rejection and path traversal/prefix confusion. The C core compiles with `-Wall -Wextra -Werror -std=c11`; temporary outputs are removed. FIFO creation is disallowed in this sandbox, so no FIFO execution claim is made. Optional XCTest fixtures additionally check actual Swift ticket/grant-key isolation and stable UI identity; these have **not** run without Xcode/Apple SDKs. Swift/ObjC compilation, generated Swift header selectors, CAppXPC import, launchd/XPC entitlement acceptance, real alert presentation, device filesystem/roothide behaviors, packages, installs and builds remain unverified. Missing native dependencies mean the full engine/device build is not ready; ship only as an explicit phase-1 source checkpoint.

Other deliberate restrictions: no terminal/exec, credentials, passcodes, protected system edits, approval writes, generic fileRead, UI automation, arbitrary host filesystem, package removal, SDK removal, or fabricated service success. Workspace/external build systems lacking a verifiable description digest are refused by this frontend instead of bypassing approval. SwiftUI manual imports can use source JSON (network/inbox); descriptor imports use CLI `--input` and no document-picker integration is included. Engine may perform network only when explicitly invoked later (for example setup, SDK import/readSources); no such calls ran in this environment.

## 2026-12-09 attachment-native source import (current cumulative source)

Historical phase-1 limitations above describe the original checkpoint, not a new device validation claim. The cumulative root-round3 frontend now exposes `apelin_native` with optional `input_path`, using the exact issuing chat SID and `DevelopmentSessionInput.open`. `DevelopmentNativeInput` validates the actual Codable descriptor sources and closed field sets before opening; SDK/toolchain/transfer requests allow exactly slot 0, and URL/inbox/catalog sources reject input. `attachmentList` is chat-tool-only metadata from this conversation's real user AttachmentMeta, latest first, max 200; no filesystem scan or template substitution.

`sourceArchiveImport` is a separate typed wire operation routed to existing mobile `apelin-environment` tasks, never an agent session or shell. Request: `{source:{index:0},fileName:"actual.zip",projectName:"new name"}`, with exact `input_path` / CLI `--input`. The worker snapshots the bounded descriptor, validates the suffix/real format/compression header and raw ZIP directory or complete decoded TAR blocks including extension payloads and EOF padding, extracts with strict ArchiveExtractor limits and validates tree links, reuses ProjectStore.createEmpty in staging, preserves all source bytes under `Source/`, then publishes via RENAME_EXCL. Original manifests are preserved; no build/external recipe is invented and no uploaded code is executed. Dedicated transfer formats remain separate.

Successful `environmentAttach` terminal state carries `result.sourceArchive`; only the stored issuing SID binds that project, and a newer session project choice is preserved. Restart never automatically repeats placement. Import returns `sourceImportedNeedsBuildConfiguration`, detected marker paths and missing native build requirements. Ordinary source archive/Theos/SwiftPM automatic compilation is not supported by this import; after explicit real configuration/environment setup, existing projectCheck/buildStart/buildAttach remain available without extra engine-bridge approval or provider credentials. Device/root confirmation remains unchanged. See the root ATTACHMENT-NATIVE-BUILD-20261209.zh-CN.md for exact ZIP restrictions, UI default-toolchain evidence and portable-vs-native validation boundaries. Eight production Swift importer fixtures were added but not executed here (no Swift/Xcode/Apple SDK).
