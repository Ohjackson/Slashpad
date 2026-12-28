// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Slashpad",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Slashpad", path: "Sources/Slashpad"),
        .testTarget(name: "SlashpadTests", dependencies: ["Slashpad"], path: "Tests/SlashpadTests"),
    ]
)
