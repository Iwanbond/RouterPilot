// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "RouterPilot",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "RouterPilot",
            path: "Sources/RouterPilot"
        )
    ]
)
