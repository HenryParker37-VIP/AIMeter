// swift-tools-version:5.9
import PackageDescription

var products: [Product] = [
    .library(name: "ClaudeMeterCore", targets: ["ClaudeMeterCore"]),
    .executable(name: "claude-meter-statusline", targets: ["ClaudeMeterStatusline"]),
]

var targets: [Target] = [
    .systemLibrary(name: "CSQLite", path: "Sources/CSQLite"),
    .target(name: "ClaudeMeterCore", dependencies: ["CSQLite"]),
    .executableTarget(name: "ClaudeMeterStatusline", dependencies: ["ClaudeMeterCore"]),
    .testTarget(name: "ClaudeMeterCoreTests", dependencies: ["ClaudeMeterCore"]),
]

// The SwiftUI menu-bar app only builds on macOS. The core engine and the
// status-line helper are platform-independent so they can be tested anywhere.
#if os(macOS)
targets.append(.executableTarget(name: "ClaudeMeterApp", dependencies: ["ClaudeMeterCore"]))
products.append(.executable(name: "AIMeter", targets: ["ClaudeMeterApp"]))
#endif

let package = Package(
    name: "AIMeter",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets
)
