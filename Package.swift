// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Burin",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CDisk"),
        .target(name: "BurinCore", dependencies: ["CDisk"]),
        .executableTarget(name: "Burin", dependencies: ["BurinCore"]),
        .executableTarget(name: "burin-cli", dependencies: ["BurinCore"]),
    ]
)
