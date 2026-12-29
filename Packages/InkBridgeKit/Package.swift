// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "InkBridgeKit",
    defaultLocalization: "zh-Hans",
    platforms: [
        .iOS(.v18),
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "InkBridgeKit",
            targets: ["InkBridgeKit"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.21"),
        .package(url: "https://github.com/swhitty/FlyingFox.git", from: "0.29.0")
    ],
    targets: [
        .target(
            name: "InkBridgeKit",
            dependencies: [
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
                .product(name: "FlyingFox", package: "FlyingFox")
            ]
        ),
        .testTarget(
            name: "InkBridgeKitTests",
            dependencies: ["InkBridgeKit"]
        )
    ],
    swiftLanguageModes: [.v6]
)
