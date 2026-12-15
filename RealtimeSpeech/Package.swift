// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RealtimeSpeech", platforms: [.macOS(.v14)],
    products: [.library(name: "RealtimeSpeech", targets: ["RealtimeSpeech"])],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.7", traits: [])
    ],
    targets: [
        .target(name: "RealtimeSpeech", dependencies: ["FluidAudio"]),
        .testTarget(name: "RealtimeSpeechTests", dependencies: ["RealtimeSpeech"])
    ]
)
