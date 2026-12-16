// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "AgentKWWK59Verification",
    platforms: [.macOS(.v14), .iOS(.v16)],
    dependencies: [
        .package(path: "../ApelinAgent"),
        .package(path: "../kwwk"),
        .package(path: "../swift-crypto"),
        .package(path: "../swift-nio")
    ],
    targets: [
        .testTarget(name: "ProductionRegressionTests", dependencies: [
            .product(name: "ApelinAgent", package: "ApelinAgent"),
            .product(name: "ApelinAgentWorker", package: "ApelinAgent"),
            .product(name: "KWWKAuth", package: "kwwk"),
            .product(name: "KWWKAgent", package: "kwwk"),
            .product(name: "KWWKMCP", package: "kwwk"),
            .product(name: "Crypto", package: "swift-crypto"),
            .product(name: "NIOConcurrencyHelpers", package: "swift-nio")
        ])
    ],
    swiftLanguageVersions: [.v5]
)
