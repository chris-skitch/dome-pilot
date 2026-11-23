// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DomeVideo",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "DomeVideo", targets: ["DomeVideo"])],
    dependencies: [.package(path: "../DomeProtocol")],
    targets: [
        .target(name: "DomeVideo", dependencies: ["DomeProtocol"]),
        .testTarget(name: "DomeVideoTests", dependencies: ["DomeVideo", "DomeProtocol"]),
    ]
)
