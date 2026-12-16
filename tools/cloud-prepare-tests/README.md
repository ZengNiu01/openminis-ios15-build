# Cloud preparation fixtures and reviewed dependency policy

Run from the repository root:

```sh
python3 -m unittest discover -s tools/cloud-prepare-tests -v
python3 scripts/cloud-prepare.py --root . --output /tmp/cloud-plan.json --plan-only
```

The tests use pure Python PBX fixtures with randomized target IDs and a small
copy of delivered real manifests/locks. They do not fake an `xcodebuild`
executable or claim an Apple build. Mocking the toolchain function in apply
tests exercises only file transformations.

The coordinator invokes the submitted script against a complete isolated copy:

```sh
python3 scripts/cloud-prepare.py --root "$WORK" --output "$OUT/evidence/prepare-report.json"
```

The submitted tree cannot be the mutation target. Preparation preserves the
Minis shared scheme and creates `MinisDevKitEngine` with exactly Apelind,
WorkerEnvironment, WorkerBuild, WorkerAgent, WorkerDiagnostics and
WorkerLogReader. It derives blueprint IDs and product paths with the existing
`tools/apelin-preflight.py` Project parser. The copy's Apelin PBX project excludes
UI targets, synchronized-group reverse exceptions and their UI package graph,
including Runestone. Source files themselves are not deleted. PBX is serialized
as quoted OpenStep plist and reparsed by the fixture tests.

Only the copy receives deployment 16.0 in project/selected-target configurations.
Missing ProviderCustomization.xcconfig is copied from the supplied example;
existing user configuration is preserved.

The cloud review restores remote official libarchive 1.0.1 to both Formats and
Kit, and remote icli 1.0.0 to Diagnostics. All Diagnostics products, including
IcliKit, IcliLaunch and IcliSystem, remain. Modern Agent sources and target lists
are retained. Its cloud constraints keep NIO 2.103.0 (within the original
>=2.98.0 and <2.104.0 runtime safety range), Crypto 4.5.2, HTTP2 1.46.0, SSL
2.37.5 and the other delivered Agent selections. Certificates 1.19.4 comes from
the supplemental acquisition evidence, not an invented resolver selection.

One deliberate cloud-only version review replaces Collections 1.7.3 (tools 6.4)
with Collections 1.1.4 at 671108c96644956dddcd89dd59c203dcdb36cec7, sourced from
`deps/main-swift/Package.resolved.candidate.json` and its delivered source.
NIO 2.103.0 and kwwk both declare Collections >=1.1.0. KWWK uses DequeModule's
append/popFirst/removeAll, present in 1.1.4; no ContainersPreview feature is
required. Atomics and System are not downgraded. The report records the original
Collections pin and reviewed replacement together.

Recommend GitHub-hosted `macos-26` and setup-xcode `latest-stable` (or an actually
installed exact 26.2 selection). Preparation measures Swift >=6.1, Xcode >=26,
and iPhoneOS SDK >=26.2. Xcode 26.2/Swift 6.2 satisfies these gates. There is no
assumption of an Xcode 27.1 installation or a custom runner label. Newer SDK
availability guards already in source are preserved.

Every delivered project/package Package.resolved is recorded with SHA256 and
all pins. After the toolchain gate passes, preparation copies every delivered
project/package lock byte-for-byte into the report directory's
provenance/input-locks/<original-relative-path>, then removes that lock from the
isolated work copy. Submitted source locks remain untouched. It emits a separate
cloud-package-selection.candidate.json; it is explicitly not resolver output.
A second preparation uses archived Agent provenance and remains idempotent.
Package@swift-*.swift variants in patched packages fail closed, since such a
manifest could silently override the cloud-owned Package.swift constraints.
Exact reviewed Agent dependencies guide real resolution without relying on
stale project lock preferences. The coordinator must run actual
xcodebuild -resolvePackageDependencies for both projects, retain its logs and
resulting locks, then compile. An iOS16 deployment setting is not proof of
binary artifact minimum OS or device runtime compatibility.
