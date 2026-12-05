// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Minicine",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "Minicine", path: "Sources/Minicine", swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
