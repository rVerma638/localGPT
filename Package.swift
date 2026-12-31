// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "localGPT",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/sqlcipher/SQLCipher.swift.git", exact: "4.22.0"),
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", exact: "2.29.0")
    ],
    targets: [
        .target(name: "ChatCore", dependencies: [.product(name: "SQLCipher", package: "SQLCipher.swift")]),
        .executableTarget(name: "Desktop", dependencies: ["ChatCore"]),
        .target(name: "HomeServer", dependencies: ["ChatCore", .product(name: "Hummingbird", package: "hummingbird")],
                resources: [.embedInCode("web/index.html"), .embedInCode("web/app.js"), .embedInCode("web/style.css"), .embedInCode("children.md"),
                            .embedInCode("web/manifest.webmanifest"), .embedInCode("web/icon-180.png"), .embedInCode("web/icon-192.png"), .embedInCode("web/icon-512.png")]),
        .executableTarget(name: "HomeApp", dependencies: ["ChatCore", "HomeServer"]),
        // For Tests/Browser only. Neither app contains it.
        .executableTarget(name: "HomeTestServer", dependencies: ["ChatCore", "HomeServer"]),
        .testTarget(name: "ChatCoreTests", dependencies: ["ChatCore", "Desktop"]),
        .testTarget(name: "HomeServerTests", dependencies: [
            "HomeServer", "HomeTestServer", .product(name: "HummingbirdTesting", package: "hummingbird")
        ])
    ]
)
