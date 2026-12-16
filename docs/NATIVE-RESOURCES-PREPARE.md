# Native resource preparation and verification

This resource-only producer implements the compiled resource contract in DEVICE-DRIVER.md. It does not build an application and never reports overall build readiness.

`recipe` now evaluates the real project's Release settings with `minis-compile.py.evaluated_settings`, then retains only `resource_context`. `iphoneos` is passed as the logical SDKROOT token; no SDK directory, SDKSettings.plist, compiler or compiler output is fabricated. The resulting context has the exact canonical hash expected by the main driver's resource phase. Supplied `--contexts` must exactly match the evaluated contexts, so raw PBX settings or caller-invented module names cannot substitute for evaluated settings.

A missing ProviderCustomization.xcconfig is a hard error by default. For this resource-only operation, `--empty-provider-config PATH` explicitly reviews JSON `{}` as an in-memory empty replacement for that one missing configuration file. This is not an implicit fallback. An existing provider configuration is read normally. The source configuration is never created or changed. Only projected resource settings and configuration hashes are retained; provider customization values are not persisted. The recipe binds the missing-file/empty-review decision and the hashes of actual configuration inputs. Preparation and verification re-evaluate them and reject drift.

Run these commands with an existing reviewed empty JSON object, and place both recipe and output outside the source tree. Output paths must not already exist.

```sh
python3 tools/minis-resources.py recipe \
  --root /var/minis/workspace/mdv \
  --empty-provider-config /var/minis/workspace/resource-followup/reviewed-empty-provider.json \
  --output /var/minis/workspace/resource-followup/recipe.json
# Review recipe.json, including contextEvaluation, target inputs, and blockers.
# Independently compute its SHA256; provide that digest below.
python3 tools/minis-resources.py prepare \
  --root /var/minis/workspace/mdv \
  --recipe /var/minis/workspace/resource-followup/recipe.json \
  --recipe-sha256 REVIEWED_SHA256 \
  --output /var/minis/workspace/resource-followup/prepared
python3 tools/minis-resources.py verify \
  --root /var/minis/workspace/mdv \
  --recipe-sha256 REVIEWED_SHA256 \
  --output /var/minis/workspace/resource-followup/prepared
```

Prepare exit code 2 means useful reviewed outputs were written but some resources remain blocked. Verify exit code 0 establishes integrity of that partial result; its JSON still says `status: blocked`. Neither result authorizes an application build. An error, including existing output, invalid review digest, source drift or unsupported input, returns exit code 1.

`output-manifest.json` contains all copied/generated outputs with exhaustive file hashes. `cache-fragment.json` contains ONLY complete target compiledResources records; it is not a complete dependency cache manifest. `preparedParts` records partially prepared target resources separately with `preparedInputs`, `requiredAllInputs`, context hash, producer, outputs and blockers. Never copy preparedParts directly into compiledResources.

To incorporate the fragment into a reviewed main cache, copy its referenced artifacts beneath the main manifest directory and rebase artifact paths without changing their bytes/hashes. Merge complete compiledResources records by target, rejecting duplicate targets. Re-pin the resulting full main cache manifest independently. For a partial target, obtain actual native compiler outputs for every remaining compiled input; combine all producer provenance, the complete current input map, identical evaluated context, noncolliding outputs, generated Swift sources and any required asset partial plists into one reviewed complete target record. Missing raw resources such as rootfs inputs must also be supplied separately. Do not overwrite a producer record with Python-only provenance after adding native compiler products.

Tests exercise the actual main driver's `Cache.artifact` and `Driver.resources` methods for the complete Widget record and all partial localization artifacts. They establish resource-consumer interoperability in isolation; they do not instantiate a full dependency cache or claim SDK/toolchain/package validation. Partial promotion is rejected by the actual complete-input comparison. No changes to minis-compile.py are required for this increment.

Verification derives all non-file manifest fields from the reviewed recipe and requires exact equality: unknown or missing fields, modified preparedParts, producer, targets, completeness flags, generated-source lists or fragment schema are rejected. Output metadata keys are explicit; file content, declared file set, destination and tree hashes must match. Unknown catalog structures and duplicate keys remain hard errors. Output reuse, source-contained output and symlink output paths are rejected.

Directory resources copy reviewed regular bytes without host metadata/xattrs and are rehashed afterward. This avoids a reproduced copytree/copy2 metadata failure on the workspace filesystem. Storyboards, XIBs and xcassets remain blocked without real compatible native compilers; their source directories/XML are never renamed or copied as pretend compiled products.

Validation command:

```sh
python3 -m unittest discover -s tools/resource-tests -v
```

The real four-target regression has six end-to-end tests plus six localization tests. It covers evaluated context identity, complete versus partial target records, main-driver consumption, missing provider default rejection, no provider file creation, modified recipe/context, unknown structures, changed output metadata/content, fragment tampering and output overwrite/source-tree rejection. Apple Foundation/device locale lookup is not tested.
