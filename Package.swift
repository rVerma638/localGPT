// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "localGPT",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ChatCore"),
        .executableTarget(name: "Desktop", dependencies: ["ChatCore"]),
        .testTarget(name: "ChatCoreTests", dependencies: ["ChatCore", "Desktop"])
    ]
)
