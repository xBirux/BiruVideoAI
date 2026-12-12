// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "IAUpscaling",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "UpscaleCore", targets: ["UpscaleCore"]),
        .executable(name: "IAUpscaling", targets: ["IAUpscaling"]),
        .executable(name: "upscale-bench", targets: ["UpscaleBench"]),
    ],
    targets: [
        .target(name: "UpscaleCore"),
        .executableTarget(name: "IAUpscaling", dependencies: ["UpscaleCore"]),
        .executableTarget(name: "UpscaleBench", dependencies: ["UpscaleCore"]),
        .testTarget(name: "UpscaleCoreTests", dependencies: ["UpscaleCore"]),
        .testTarget(name: "IAUpscalingTests", dependencies: ["IAUpscaling", "UpscaleCore"]),
    ]
)
