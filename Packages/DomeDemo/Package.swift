// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DomeDemo",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "DomeDemo", targets: ["DomeDemo"])],
    dependencies: [.package(path: "../DomeProtocol")],
    targets: [
        .target(name: "DomeDemo", dependencies: ["DomeProtocol"]),
        .testTarget(name: "DomeDemoTests", dependencies: ["DomeDemo", "DomeProtocol"]),
    ]
)
