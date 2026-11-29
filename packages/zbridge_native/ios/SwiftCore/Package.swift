// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ZBridgeSwiftCore",
    platforms: [
        .macOS(.v13),
        .iOS(.v15),
    ],
    products: [
        .library(name: "ZBridgeSwiftCore", targets: ["ZBridgeSwiftCore"]),
    ],
    targets: [
        .target(name: "ZBridgeSwiftCore"),
        .testTarget(
            name: "ZBridgeSwiftCoreTests",
            dependencies: ["ZBridgeSwiftCore"]
        ),
    ]
)
