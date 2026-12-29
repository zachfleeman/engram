// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Engram",
    platforms: [
        .macOS(.v15),
        .iOS(.v18)
    ],
    products: [
        .library(name: "EngramCore", targets: ["EngramCore"]),
        .library(name: "EngramSync", targets: ["EngramSync"]),
        .library(name: "EngramEditor", targets: ["EngramEditor"]),
        .executable(name: "engram-cli", targets: ["EngramCLI"]),
    ],
    targets: [
        .target(
            name: "EngramCore",
            path: "Sources/EngramCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "EngramSync",
            dependencies: ["EngramCore"],
            path: "Sources/EngramSync"
        ),
        .target(
            name: "EngramEditor",
            dependencies: ["EngramCore"],
            path: "Sources/EngramEditor"
        ),
        .executableTarget(
            name: "EngramCLI",
            dependencies: ["EngramCore", "EngramSync"],
            path: "Sources/EngramCLI"
        ),
        .testTarget(
            name: "EngramCoreTests",
            dependencies: ["EngramCore"],
            path: "Tests/EngramCoreTests"
        ),
        .testTarget(
            name: "EngramSyncTests",
            dependencies: ["EngramSync", "EngramCore"],
            path: "Tests/EngramSyncTests"
        ),
        .testTarget(
            name: "EngramEditorTests",
            dependencies: ["EngramEditor", "EngramCore"],
            path: "Tests/EngramEditorTests"
        ),
        .testTarget(
            name: "EngramCLITests",
            dependencies: ["EngramCLI", "EngramCore", "EngramSync"],
            path: "Tests/EngramCLITests"
        ),
    ]
)
