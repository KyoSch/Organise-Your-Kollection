// swift-tools-version:5.9
// OYK — Organise Your Kollection
import PackageDescription

let package = Package(
    name: "OYK",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "OYKCore", targets: ["OYKCore"]),
        .executable(name: "OYK", targets: ["OYKApp"]),
        .executable(name: "oyk-cli", targets: ["oyk-cli"]),
    ],
    targets: [
        .target(name: "OYKCore"),
        .executableTarget(name: "OYKApp", dependencies: ["OYKCore"]),
        .executableTarget(name: "oyk-cli", dependencies: ["OYKCore"]),
        .testTarget(name: "OYKCoreTests", dependencies: ["OYKCore"]),
    ]
)
