// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Solo",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Solo", targets: ["Solo"])
    ],
    targets: [
        .target(
            name: "SoloCore",
            path: "Sources/SoloCore"
        ),
        .executableTarget(
            name: "Solo",
            dependencies: ["SoloCore"],
            path: "Sources/Solo"
        ),
        .testTarget(
            name: "SoloCoreTests",
            dependencies: ["SoloCore"],
            path: "Tests/SoloCoreTests"
        )
    ]
)
