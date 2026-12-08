// swift-tools-version:6.0
import PackageDescription

// Layering (one-way): SpilloverCore <- spillover (CLI), spillover-launch, SpilloverApp.
// All logic lives in SpilloverCore; the executables are thin. See docs/architecture.md.
//
// macOS builds everything, unchanged. Linux builds the core, the CLI, the launcher and the
// tests: the menu-bar app is macOS-only, SQLite comes through a system-library module, and
// SHA-256 comes from swift-crypto (CryptoKit is Apple-only).

#if os(Linux)
let coreDependencies: [Target.Dependency] = [
    "CSQLite",
    .product(name: "Crypto", package: "swift-crypto"),
]
let platformDependencies: [Package.Dependency] = [
    .package(url: "https://github.com/apple/swift-crypto.git", "3.9.1"..<"4.0.0"),
]
let platformTargets: [Target] = [
    .systemLibrary(name: "CSQLite", path: "Sources/CSQLite"),
]
let appProducts: [Product] = []
#else
let coreDependencies: [Target.Dependency] = []
let platformDependencies: [Package.Dependency] = []
let platformTargets: [Target] = [
    .executableTarget(
        name: "SpilloverApp",
        dependencies: ["SpilloverCore"],
        path: "Sources/SpilloverApp"
    ),
]
let appProducts: [Product] = [
    .executable(name: "SpilloverApp", targets: ["SpilloverApp"]),
]
#endif

let package = Package(
    name: "Spillover",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SpilloverCore", targets: ["SpilloverCore"]),
        .executable(name: "spillover", targets: ["spillover"]),
        .executable(name: "spillover-launch", targets: ["spillover-launch"]),
    ] + appProducts,
    dependencies: platformDependencies,
    targets: [
        .target(
            name: "SpilloverCore",
            dependencies: coreDependencies,
            path: "Sources/SpilloverCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "spillover",
            dependencies: ["SpilloverCore"],
            path: "Sources/spillover"
        ),
        .executableTarget(
            name: "spillover-launch",
            dependencies: ["SpilloverCore"],
            path: "Sources/spillover-launch"
        ),
        .testTarget(
            name: "SpilloverCoreTests",
            dependencies: ["SpilloverCore"],
            path: "Tests/SpilloverCoreTests"
        ),
    ] + platformTargets,
    swiftLanguageModes: [.v5]
)
