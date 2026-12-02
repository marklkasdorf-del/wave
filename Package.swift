// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Wave",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Wave", targets: ["Wave"])],
    targets: [
        // Pure gesture brain: no AVFoundation / Vision / AppKit.
        .target(name: "WaveCore"),
        .executableTarget(name: "Wave", dependencies: ["WaveCore"]),
        .testTarget(name: "WaveCoreTests", dependencies: ["WaveCore"]),
    ]
)
