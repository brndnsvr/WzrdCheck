// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "WzrdCheck",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "WzrdCheck", targets: ["WzrdCheck"]),
        .library(name: "WzrdCheckCore", targets: ["WzrdCheckCore"]),
    ],
    targets: [
        .target(name: "WzrdCheckCore"),
        .executableTarget(
            name: "WzrdCheck",
            dependencies: ["WzrdCheckCore"]
        ),
        .testTarget(
            name: "WzrdCheckCoreTests",
            dependencies: ["WzrdCheckCore"]
        ),
    ]
)
