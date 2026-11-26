// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Binterez",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Binterez",
            path: "Sources/Binterez",
            swiftSettings: [.unsafeFlags(["-swift-version", "5"])]
        )
    ]
)
