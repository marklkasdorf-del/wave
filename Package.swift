// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Wave",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Wave", targets: ["Wave"])],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")],
    targets: [
        // Pure gesture brain: no AVFoundation / Vision / AppKit.
        .target(name: "WaveCore"),
        .executableTarget(name: "Wave", dependencies: ["WaveCore", .product(name: "Sparkle", package: "Sparkle")]),
        .testTarget(name: "WaveCoreTests", dependencies: ["WaveCore", .product(name: "Sparkle", package: "Sparkle")]),
    ]
)
