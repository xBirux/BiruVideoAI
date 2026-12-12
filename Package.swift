// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BiruVideoAI",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "BiruVideoAI", targets: ["BiruVideoAI"]),
        .executable(name: "upscale-bench", targets: ["UpscaleBench"]),
    ],
    targets: [
        .target(name: "UpscaleCore"),
        .executableTarget(name: "BiruVideoAI", dependencies: ["UpscaleCore"]),
        .executableTarget(name: "UpscaleBench", dependencies: ["UpscaleCore"]),
        .testTarget(name: "UpscaleCoreTests", dependencies: ["UpscaleCore"]),
        .testTarget(name: "BiruVideoAITests", dependencies: ["BiruVideoAI", "UpscaleCore"]),
    ]
)
