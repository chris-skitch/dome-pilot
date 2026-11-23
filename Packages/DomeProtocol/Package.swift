// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DomeProtocol",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "DomeProtocol", targets: ["DomeProtocol"])],
    targets: [
        .target(name: "DomeProtocol"),
        .testTarget(name: "DomeProtocolTests", dependencies: ["DomeProtocol"]),
    ]
)
