// swift-tools-version: 6.0
import PackageDescription

// App-level integration tests: the real RobotSession, VideoFeed and PairingCoordinator
// against the in-process DemoUnit, asserting on the unit's state. Test target only; the
// empty library exists so SwiftPM has a non-test target to build.
let package = Package(
    name: "DomeIntegrationTests",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "DomeIntegrationSupport", targets: ["DomeIntegrationSupport"])],
    dependencies: [
        .package(path: "../DomeProtocol"),
        .package(path: "../DomeSession"),
        .package(path: "../DomeDemo"),
        .package(path: "../DomeVideo"),
        .package(path: "../DomeDiscovery"),
    ],
    targets: [
        .target(name: "DomeIntegrationSupport"),
        .testTarget(name: "DomeIntegrationTests", dependencies: [
            .product(name: "DomeProtocol", package: "DomeProtocol"),
            .product(name: "DomeSession", package: "DomeSession"),
            .product(name: "DomeDemo", package: "DomeDemo"),
            .product(name: "DomeVideo", package: "DomeVideo"),
            .product(name: "DomeDiscovery", package: "DomeDiscovery"),
        ]),
    ]
)
