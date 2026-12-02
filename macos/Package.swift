// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Reel",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "Reel", path: "Sources/Reel", swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
