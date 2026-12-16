# Source closure

The authoritative human report is `../../docs/LIBGIT2-SOURCE.md` (from this directory, `../../` is the project root; use project-root `docs/LIBGIT2-SOURCE.md`).

- `src/`: complete exact source trees, checked byte-for-byte against original source archives.
- `archives/`: original codeload source archives, not precompiled XCFrameworks.
- `sources.lock.json`: versions, commits, URLs and archive SHA256.
- `inventory.json`: each source file's size/SHA256 and symlink targets.
- `wrapper-provenance.json`: original wrapper catalog and file SHA256.
- `licenses.json`, `licenses/`: original license notices and provenance.
- `evidence/`: real source verification, build logs, TLS/repository test result and missing-SDK preflight.
- Build assets are outside this source tree at `/var/minis/workspace/completion-1556/libgit2-build/`. Build/test scripts default there and reject output inside the project. The migrated CMake caches retain old paths: delete the external cache before a full rebuild. These assets are not source delivery or iOS/device artifacts.

From project root:

```sh
python3 tools/libgit2-source-verify.py
python3 tools/libgit2-source-build.py linux --jobs 2
python3 tools/libgit2-source-test.py
```

The iOS recipe requires a user-provided real Apple SDK and LLVM tools. No Apple SDK was available here; iOS build/device execution is not claimed. Original wrapper uses SecureTransport/CommonCrypto and exec SSH, not libssh2/mbedTLS. Supplemental Linux backends are explicitly distinguished in the source lock.
