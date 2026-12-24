// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DJ-NB",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "DJ-NB", targets: ["ShadySkin"])],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "ShadyCore", dependencies: ["CSQLite"]),
        .executableTarget(name: "ShadySkin", dependencies: ["ShadyCore"]),
        .testTarget(name: "ShadyCoreTests", dependencies: ["ShadyCore", "CSQLite"])
    ]
)
