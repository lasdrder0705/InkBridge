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
        .package(url: "https://github.com/swhitty/FlyingFox.git", from: "0.29.0"),
        .package(path: "../NeuTTSRuntime")
    ],
    targets: [
        // 使用 k2-fsa/sherpa-onnx v2.0.4 官方一体化 shared-onnxruntime-static XCFramework：
        // 1) 内置静态链接 ONNX Runtime，避免上游 csukuangfj/onnxruntime-libs macOS 压缩包中
        //    坏符号链接（Versions/A/Resources/Resources）在 Swift 6.4+ 严格解压校验下失败；
        // 2) 通过 `.when(platforms: [.iOS])` / `.when(platforms: [.macOS])` 自动排除 `.macCatalyst`，
        //    确保 iOS 真机/模拟器、macOS `swift test` 与 Mac Catalyst 全平台无错误编译。
        .binaryTarget(
            name: "SherpaOnnxIOS",
            url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/sherpa-onnx-v2.0.4-ios-shared-onnxruntime-static.xcframework.zip",
            checksum: "0b32e79eb69e2bca443ec173a84045e91415293eb772abc64822097f0d5d5c15"
        ),
        .binaryTarget(
            name: "SherpaOnnxMacOS",
            url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/sherpa-onnx-v2.0.4-macos-shared-onnxruntime-static.xcframework.zip",
            checksum: "cbd9bcae9fdb40bae1ed1420ac5d51ee22f1a6c8a472cfe3ed75d41aa9e3a075"
        ),
        .target(
            name: "InkBridgeKit",
            dependencies: [
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
                .product(name: "FlyingFox", package: "FlyingFox"),
                .product(name: "NeuTTSRuntime", package: "NeuTTSRuntime"),
                .product(
                    name: "NeuTTS",
                    package: "NeuTTSRuntime",
                    condition: .when(platforms: [.iOS, .macOS])
                ),
                .target(name: "SherpaOnnxIOS", condition: .when(platforms: [.iOS])),
                .target(name: "SherpaOnnxMacOS", condition: .when(platforms: [.macOS]))
            ],
            resources: [
                .copy("Resources/Voice")
            ]
        ),
        .testTarget(
            name: "InkBridgeKitTests",
            dependencies: ["InkBridgeKit"]
        )
    ],
    swiftLanguageModes: [.v6]
)
