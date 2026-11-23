// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DomeSession",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "DomeSession", targets: ["DomeSession"])],
    dependencies: [.package(path: "../DomeProtocol")],
    targets: [
        .target(name: "DomeSession", dependencies: ["DomeProtocol"]),
        .testTarget(name: "DomeSessionTests", dependencies: ["DomeSession", "DomeProtocol"]),
    ]
)
