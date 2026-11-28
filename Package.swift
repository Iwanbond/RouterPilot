// swift-tools-version:6.4
import PackageDescription

let package = Package(
    name: "RouterPilot",
    defaultLocalization: "ru",
    platforms: [.macOS(.v14), .iOS(.v27)],
    products: [
        .library(name: "RouterPilotKit", targets: ["RouterPilotKit"]),
    ],
    dependencies: [
        // Citadel provides aes128-ctr (Dropbear on OpenWrt offers no AES-GCM)
        // on top of its swift-nio-ssh fork; the exec channel is our own.
        .package(url: "https://github.com/orlandos-nl/Citadel.git", from: "0.12.1"),
        .package(url: "https://github.com/Wellz26/swift-nio-ssh.git", "0.3.4" ..< "0.4.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
        // 1.7 does not compile with the Swift 6.4 toolchain of Xcode 27 beta
        // (stdlib iterator protocols changed under it).
        .package(url: "https://github.com/apple/swift-collections.git", "1.1.0" ..< "1.6.0"),
    ],
    targets: [
        .target(
            name: "RouterPilotSSH",
            dependencies: [
                .product(name: "Citadel", package: "Citadel"),
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                // Only here so the version cap above also applies when the
                // package is consumed by the iOS Xcode project.
                .product(name: "DequeModule", package: "swift-collections"),
            ],
            path: "Sources/RouterPilotSSH"
        ),
        .target(
            name: "RouterPilotKit",
            dependencies: [
                "RouterPilotSSH",
            ],
            path: "Sources/RouterPilotKit",
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "RouterPilot",
            dependencies: [
                "RouterPilotKit",
                "RouterPilotSSH",
            ],
            path: "Sources/RouterPilot"
        ),
        .testTarget(name: "RouterPilotKitTests", dependencies: ["RouterPilotKit"], path: "Tests/RouterPilotKitTests"),
    ],
    swiftLanguageModes: [.v5]
)
