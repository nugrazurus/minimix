// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MiniMix",
    platforms: [.macOS(.v26)],
    targets: [
        .target(
            name: "MiniMixKit",
            path: "Sources/MiniMixKit",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "MiniMix",
            dependencies: ["MiniMixKit"],
            path: "Sources/MiniMix",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "MiniMixKitTests",
            dependencies: ["MiniMixKit"],
            path: "Tests/MiniMixKitTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
