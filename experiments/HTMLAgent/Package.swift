// swift-tools-version: 5.10
import PackageDescription

// Only reusable editor code is linked into InkBridge. The development runner
// and its application lifecycle are deliberately excluded from this target.
let package = Package(
    name: "InkBridgeAuthoring",
    platforms: [.iOS("18.0"), .macCatalyst("18.0"), .macOS(.v14)],
    products: [.library(name: "InkBridgeAuthoring", targets: ["InkBridgeAuthoring"])],
    targets: [
        .target(name: "InkBridgeAuthoring", path: "native",
                exclude: ["Application.swift"],
                resources: [.copy("Packed/editor.html"), .copy("Packed/reader-math.js"), .copy("Packed/THIRD_PARTY.txt")])
    ]
)
