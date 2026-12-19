// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "hushbat",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "HushbatDictationCore", targets: ["HushbatDictationCore"]),
        .library(name: "HushbatDictationKit", targets: ["HushbatDictationKit"]),
        .executable(name: "hushbat", targets: ["hushbat"]),
        .executable(name: "LocalFlowClipboard", targets: ["LocalFlowClipboard"]),
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.1.1"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.4"),
    ],
    targets: [
        .target(name: "HushbatDictationCore"),
        .target(name: "HushbatDictationKit", dependencies: [
            "HushbatDictationCore",
            .product(name: "WhisperKit", package: "argmax-oss-swift"),
            .product(name: "FluidAudio", package: "FluidAudio"),
        ], resources: [.process("Resources")]),
        .executableTarget(name: "hushbat", dependencies: [
            "HushbatDictationCore",
            "HushbatDictationKit",
            .product(name: "WhisperKit", package: "argmax-oss-swift"),
            .product(name: "FluidAudio", package: "FluidAudio"),
        ]),
        .executableTarget(name: "LocalFlowClipboard"),
        .testTarget(name: "HushbatCLITests", dependencies: ["hushbat"]),
        .testTarget(name: "HushbatDictationCoreTests", dependencies: ["HushbatDictationCore"]),
        .testTarget(name: "HushbatDictationKitTests", dependencies: ["HushbatDictationKit"]),
    ],
    swiftLanguageModes: [.v6]
)
