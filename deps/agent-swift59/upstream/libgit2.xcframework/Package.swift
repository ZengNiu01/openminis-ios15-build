// swift-tools-version: 5.9

import Foundation
import PackageDescription

// Script/build.sh leaves the xcframework it just built in BinaryTarget/, which
// is gitignored. Prefer it when it is there, so a local build can be tested
// before it has been released anywhere.
let localXCFramework = "BinaryTarget/libgit2.xcframework"
let localXCFrameworkExists = FileManager.default.fileExists(
    atPath: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent(localXCFramework)
        .path
)

let libgit2Target: Target = localXCFrameworkExists
    ? .binaryTarget(name: "libgit2", path: localXCFramework)
    : .binaryTarget(
        name: "libgit2",
        url: "https://github.com/Lakr233/libgit2.xcframework/releases/download/upstream.49e408b3208b.1/libgit2.xcframework.zip",
        checksum: "5d571954b6dbfc428f78514150e80ae3e9a147a12d4669dbaa5a6a44804f8473"
    )

let package = Package(
    name: "GitKit",
    platforms: [
        .macOS(.v11),
        .iOS(.v15),
    ],
    products: [
        // The binary is static either way. This picks how the wrapper around
        // it is linked into your app: straight in, or as one dylib shared by
        // several targets or extensions.
        .library(name: "GitKit", targets: ["GitKit"]),
        .library(name: "GitKitDynamic", type: .dynamic, targets: ["GitKit"]),
    ],
    targets: [
        libgit2Target,
        .target(
            name: "GitKit",
            dependencies: ["libgit2"],
            linkerSettings: [
                // xdiff, llhttp and sha1dc are already inside the static
                // archive. Everything else libgit2 calls ships in every Apple
                // SDK, so it is linked from the system instead of vendored:
                // SecureTransport for TLS, CommonCrypto for SHA-256.
                .linkedLibrary("z"),
                .linkedLibrary("iconv"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Security"),
            ]
        ),
        .testTarget(
            name: "GitKitTests",
            dependencies: ["GitKit"]
        ),
    ]
)
