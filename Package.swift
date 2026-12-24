// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "localGPT",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/sqlcipher/SQLCipher.swift.git", exact: "4.22.0")
    ],
    targets: [
        .target(name: "ChatCore", dependencies: [.product(name: "SQLCipher", package: "SQLCipher.swift")]),
        .executableTarget(name: "Desktop", dependencies: ["ChatCore"]),
        .testTarget(name: "ChatCoreTests", dependencies: ["ChatCore", "Desktop"])
    ]
)
