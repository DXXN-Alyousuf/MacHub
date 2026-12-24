// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MacHub",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.17.5")
    ],
    targets: [
        .target(name: "MacHubCore", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]),
        // Spoke, ScrollShot and Quill app code was written for Swift 5 mode
        .executableTarget(name: "MacHub", dependencies: ["MacHubCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "MacHubCoreTests", dependencies: ["MacHubCore"]),
        .testTarget(name: "MacHubTests", dependencies: ["MacHub"], swiftSettings: [.swiftLanguageMode(.v5)])
    ],
    swiftLanguageModes: [.v6]
)
