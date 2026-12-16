# libgit2.xcframework

[libgit2](https://github.com/libgit2/libgit2) as a Swift package, built as one
static xcframework for iOS and macOS. HTTPS goes through the platform's own TLS,
so there is no OpenSSL inside. A GitHub Action follows the pinned libgit2
release series and rebuilds when a new patch release appears.

## Usage

```swift
.package(url: "https://github.com/Lakr233/libgit2.xcframework.git", from: "1.0.0")
```

Then pick one of the two products:

| Product         | What you get                                                               |
| --------------- | -------------------------------------------------------------------------- |
| `GitKit`        | Linked straight into your target. The default; nothing to embed or sign.   |
| `GitKitDynamic` | The same code as one dylib, for sharing between an app and its extensions. |

The archive itself is static either way -- the product only decides how the thin
Swift wrapper around it is linked. `import GitKit` re-exports the C module
`libgit2`, which is the whole public API in `git2.h`.

```swift
import GitKit

git_libgit2_init()

var options = git_clone_options()
git_clone_options_init(&options, UInt32(GIT_CLONE_OPTIONS_VERSION))
options.fetch_opts.depth = 1   // shallow

var repository: OpaquePointer?
let error = git_clone(&repository, "https://github.com/libgit2/TestGitRepository.git", path, &options)
if error == 0 {
    git_repository_free(repository)
}
```

`Tests/GitKitTests/ShallowCloneTests.swift` has the full pattern: one branch at
depth 1, with a progress callback that can cancel the transfer.

## Platforms

| Platform      | Architectures | Minimum deployment target |
| ------------- | ------------- | ------------------------- |
| iOS           | arm64 arm64e  | 15.0                      |
| iOS Simulator | arm64         | 15.0                      |
| macOS         | arm64         | 11.0                      |

The floors written into each `Info.plist` are read back out of the built binary,
so they reflect what the toolchain actually produced rather than what the build
asked for.

## What is compiled in

| Feature        | Backend                                                         |
| -------------- | --------------------------------------------------------------- |
| HTTPS          | SecureTransport, from the SDK; the system trust store           |
| SHA-1          | libgit2's bundled collision-detecting SHA-1 (sha1dc)            |
| SHA-256        | CommonCrypto                                                    |
| SSH            | `exec`: runs the `ssh` binary found on `PATH` (OpenSSH)         |
| zlib, iconv    | The Apple SDKs                                                  |
| Regex          | The system's `regcomp_l` (macOS) or `regcomp` (iOS)             |
| HTTP parsing   | libgit2's bundled llhttp                                        |
| Diff           | libgit2's bundled xdiff                                         |
| Threads, nsec  | On                                                              |

Shallow clone and fetch (`git_fetch_options.depth`) are supported; libgit2 has
had them since 1.7.

**SSH.** libssh2 has no CommonCrypto or SecureTransport backend, so taking it
would mean vendoring OpenSSL or mbedTLS for SSH alone. libgit2's `exec` SSH
transport instead runs OpenSSH, the way the git command line does: it honours
`GIT_SSH`, `GIT_SSH_COMMAND` and `core.sshCommand`, and uses ssh's own keys,
agent and `known_hosts` -- libgit2's credential and certificate callbacks are
not consulted for SSH. Where no `ssh` binary can be run, which is every
sandboxed iOS app, an `ssh://` or `git@` URL fails at connect and HTTPS is the
way in.

**SecureTransport** is deprecated by Apple but still in every SDK, and it is
libgit2's own default on Apple platforms. It speaks TLS 1.2, which every
current forge accepts. The alternative, mbedTLS, would put a second TLS stack
and certificate store in the app.

Left out: NTLM and SPNEGO (GSSAPI), which are for corporate HTTP proxies;
PCRE2, redundant with the system regex; the bundled zlib, redundant with the
SDK's; the `git2` CLI, examples and tests.

libgit2 is compiled with hidden visibility. Only `git_*` and the deprecated
`giterr_*` entry points are exported, so llhttp, xdiff and sha1dc symbols stay
local to the archive.

## Licence

**libgit2 is GPLv2 with a linking exception.** The exception lets you link the
compiled library into any program and distribute that program under terms of
your choosing; distributing libgit2 itself, modified or on its own, follows the
GPLv2. The bundled xdiff is LGPL-2.1-or-later, llhttp and sha1dc are MIT.

Every notice a binary redistribution needs is in [`LICENSE`](LICENSE), and the
release zip carries them too, in `libgit2.xcframework/Licenses/`:

| File                    | Covers                                                            |
| ----------------------- | ----------------------------------------------------------------- |
| `libgit2-COPYING.txt`   | libgit2, plus xdiff, sha1dc, wildmatch and its other bundled code |
| `llhttp-LICENSE-MIT.txt`| llhttp                                                            |
| `LICENSE.txt`           | this repository's `LICENSE`, the packaging (MIT) and all of the above |

The packaging in this repository -- scripts, manifest, Swift wrapper and tests
-- is MIT.

## Building locally

```bash
./Script/build.sh
```

Fetches the pinned libgit2 into `build/src`, builds every variant, assembles
`build/libgit2.xcframework.zip`, and rewrites `Package.swift` with the new
checksum. It also leaves the unzipped framework in `BinaryTarget/`, which
`Package.swift` prefers over the released URL -- so `swift test` picks up a
local build without any manifest editing.

To go back to the released binary, delete `BinaryTarget/` **and** clear the
manifest cache -- SwiftPM keys that cache on the manifest's contents, not on the
filesystem the manifest looked at:

```bash
rm -rf BinaryTarget .build && swift package purge-cache
```

One platform group at a time:

```bash
./Script/build-platform.sh ios ./build/dest      # macos ios
./Script/merge-xcframework.sh ./build/dest ./build/libgit2.xcframework.zip
```

Re-pin to the newest patch release of the pinned series:

```bash
./Script/resolve-upstream.sh latest --write
```

Check that the package builds everywhere and the clone tests pass:

```bash
./Script/test.sh
```

## Releases

Every published binary comes from the **Build libgit2** workflow, never from a
local build. Two tags come out of each run:

| Tag                       | Holds                                                     |
| ------------------------- | --------------------------------------------------------- |
| `upstream.<ref>.<rev>`    | `libgit2.xcframework.zip`, keyed to the libgit2 commit    |
| `<major>.<minor>.<patch>` | The package release you depend on                         |

`<ref>` is the first 12 characters of the pinned libgit2 commit and `<rev>`
counts rebuilds of that same commit. `Package.swift` is rewritten by the
workflow to point at the storage tag it just published.

The daily schedule re-pins to the newest patch of the pinned series (1.9.x) and
builds only when that commit has never been published. A new libgit2 minor or
major changes the C API, so moving to one is a deliberate edit of
`Upstream.versions` and a new package minor or major.

## Credits

- [libgit2](https://github.com/libgit2/libgit2) -- GPLv2 with linking exception
- [llhttp](https://github.com/nodejs/llhttp) -- MIT, bundled by libgit2
- [xdiff](http://www.xmailserver.org/xdiff-lib.html) -- LGPL-2.1-or-later, bundled by libgit2
- [sha1collisiondetection](https://github.com/cr-marcstevens/sha1collisiondetection) -- MIT, bundled by libgit2
- Packaging follows [Lakr233/libarchive.xcframework](https://github.com/Lakr233/libarchive.xcframework)
