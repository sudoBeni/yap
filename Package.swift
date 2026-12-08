// swift-tools-version:6.1
import PackageDescription

let package = Package(
    name: "Yap",
    platforms: [.macOS(.v15)],
    dependencies: [
        // Kokoro, the offline voice for English text, on the Neural Engine. Only the TTS part.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.6", traits: ["TTS"]),
    ],
    targets: [
        .executableTarget(
            name: "Yap",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/Yap",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
