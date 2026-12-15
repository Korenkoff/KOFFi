// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "KOFFi",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "KOFFiCore",
            path: "Sources/KOFFiCore"
        ),
        .executableTarget(
            name: "KOFFi",
            dependencies: ["KOFFiCore"],
            path: "Sources/KOFFiApp"
        ),
        .testTarget(
            name: "KOFFiTests",
            dependencies: ["KOFFiCore"],
            path: "Tests/KOFFiTests"
        )
    ]
)
