// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "IAUpscaling",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "UpscaleCore", targets: ["UpscaleCore"]),
        .executable(name: "IAUpscaling", targets: ["IAUpscaling"]),
    ],
    targets: [
        .target(name: "UpscaleCore"),
        .executableTarget(name: "IAUpscaling", dependencies: ["UpscaleCore"]),
        .testTarget(name: "UpscaleCoreTests", dependencies: ["UpscaleCore"]),
    ]
)
