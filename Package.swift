// swift-tools-version: 6.0
import PackageDescription

#if os(Linux)
let coreDependencies: [Target.Dependency] = ["CSQLite", "COpenSSL", "CZlib"]
let coreLinkerSettings: [LinkerSetting] = []
var packageProducts: [Product] = [
    .library(name: "EngramCore", targets: ["EngramCore"]),
    .library(name: "EngramSync", targets: ["EngramSync"]),
    .executable(name: "engram-cli", targets: ["EngramCLI"]),
    .executable(name: "engram", targets: ["EngramLinux"]),
]
var packageTargets: [Target] = [
    .systemLibrary(name: "CSQLite", path: "Sources/CSQLite", pkgConfig: "sqlite3"),
    .systemLibrary(name: "COpenSSL", path: "Sources/COpenSSL", pkgConfig: "openssl"),
    .systemLibrary(name: "CZlib", path: "Sources/CZlib", pkgConfig: "zlib"),
    .systemLibrary(name: "CAdwaita", path: "Sources/CAdwaita", pkgConfig: "libadwaita-1"),
    .systemLibrary(name: "CWebKit", path: "Sources/CWebKit", pkgConfig: "webkitgtk-6.0"),
    .target(
        name: "EngramCore",
        dependencies: coreDependencies,
        path: "Sources/EngramCore",
        linkerSettings: coreLinkerSettings
    ),
    .target(
        name: "EngramSync",
        dependencies: ["EngramCore"],
        path: "Sources/EngramSync"
    ),
    .executableTarget(
        name: "EngramCLI",
        dependencies: ["EngramCore", "EngramSync"],
        path: "Sources/EngramCLI"
    ),
    .executableTarget(
        name: "EngramLinux",
        dependencies: ["EngramCore", "EngramSync", "CAdwaita", "CWebKit"],
        path: "Sources/EngramLinux"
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
        name: "EngramCLITests",
        dependencies: ["EngramCLI", "EngramCore", "EngramSync"],
        path: "Tests/EngramCLITests"
    ),
]
#else
var packageProducts: [Product] = [
    .library(name: "EngramCore", targets: ["EngramCore"]),
    .library(name: "EngramSync", targets: ["EngramSync"]),
    .library(name: "EngramEditor", targets: ["EngramEditor"]),
    .executable(name: "engram-cli", targets: ["EngramCLI"]),
]
var packageTargets: [Target] = [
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
#endif

let package = Package(
    name: "Engram",
    platforms: [
        .macOS(.v15),
        .iOS(.v18)
    ],
    products: packageProducts,
    targets: packageTargets
)
