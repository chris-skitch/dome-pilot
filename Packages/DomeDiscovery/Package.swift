// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DomeDiscovery",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "DomeDiscovery", targets: ["DomeDiscovery"])],
    dependencies: [.package(path: "../DomeProtocol")],
    targets: [
        .target(name: "DomeDiscovery", dependencies: ["DomeProtocol"]),
        .testTarget(name: "DomeDiscoveryTests", dependencies: ["DomeDiscovery", "DomeProtocol"]),
    ]
)
