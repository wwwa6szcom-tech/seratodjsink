// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SHADY-SKIN",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "SHADY-SKIN", targets: ["ShadySkin"])],
    targets: [
        .target(name: "ShadyCore"),
        .executableTarget(name: "ShadySkin", dependencies: ["ShadyCore"]),
        .testTarget(name: "ShadyCoreTests", dependencies: ["ShadyCore"])
    ]
)
