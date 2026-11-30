// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ShutterDropSwiftCore",
    platforms: [
        .macOS(.v13),
        .iOS(.v15),
    ],
    products: [
        .library(name: "ShutterDropSwiftCore", targets: ["ShutterDropSwiftCore"]),
    ],
    targets: [
        .target(name: "ShutterDropSwiftCore"),
        .testTarget(
            name: "ShutterDropSwiftCoreTests",
            dependencies: ["ShutterDropSwiftCore"]
        ),
    ]
)
