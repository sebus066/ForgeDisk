// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ForgeDisk",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CDisk"),
        .target(name: "ForgeDiskCore", dependencies: ["CDisk"]),
        .executableTarget(name: "ForgeDisk", dependencies: ["ForgeDiskCore"]),
        .executableTarget(name: "forgedisk-cli", dependencies: ["ForgeDiskCore"]),
    ]
)
