// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "texwatch",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "texwatch", targets: ["texwatch"]),
        .library(name: "TeXWatchCore", targets: ["TeXWatchCore"]),
    ],
    targets: [
        .target(name: "TeXWatchCore"),
        .executableTarget(name: "texwatch", dependencies: ["TeXWatchCore"]),
        .testTarget(name: "TeXWatchCoreTests", dependencies: ["TeXWatchCore"]),
    ]
)
