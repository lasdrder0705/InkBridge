// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NeuTTSRuntime",
    defaultLocalization: "zh-Hans",
    platforms: [
        .iOS(.v18),
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "NeuTTS",
            targets: ["NeuTTS"]
        ),
        .library(
            name: "NeuTTSRuntime",
            targets: ["NeuTTSRuntime"]
        )
    ],
    targets: [
        .binaryTarget(
            name: "NeuTTS",
            path: "Frameworks/NeuTTS.xcframework"
        ),
        .target(
            name: "NeuTTSRuntime",
            dependencies: [
                .target(name: "NeuTTS", condition: .when(platforms: [.iOS, .macOS]))
            ],
            path: ".",
            exclude: [
                "Frameworks",
                "Tests",
                "LICENSE",
                "THIRD_PARTY_NOTICES.md",
                "Package.swift"
            ],
            sources: ["Sources/NeuTTSRuntime"],
            resources: [
                .copy("Resources/Voices")
            ]
        ),
        .testTarget(
            name: "NeuTTSRuntimeTests",
            dependencies: ["NeuTTSRuntime"],
            path: "Tests/NeuTTSRuntimeTests"
        )
    ],
    swiftLanguageModes: [.v6]
)
