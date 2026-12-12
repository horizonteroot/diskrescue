// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DiskCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DiskCore", targets: ["DiskCore"]),
        .executable(name: "diskrescue-scan", targets: ["diskrescue-scan"]),
    ],
    targets: [
        .target(name: "DiskCore"),
        .executableTarget(name: "diskrescue-scan", dependencies: ["DiskCore"]),
        .testTarget(name: "DiskCoreTests", dependencies: ["DiskCore"]),
    ]
)
