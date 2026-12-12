// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Perch",
    platforms: [.macOS(.v26)],
    dependencies: [
        // Reactions and replies use Messages through Accessibility.
        .package(url: "https://github.com/beeper/platform-imessage.git", exact: "0.26.8"),
    ],
    targets: [
        .executableTarget(
            name: "Perch",
            dependencies: [.product(name: "IMessage", package: "platform-imessage")],
            swiftSettings: [.defaultIsolation(MainActor.self)]),
        .testTarget(name: "PerchTests", dependencies: ["Perch"], swiftSettings: [.defaultIsolation(MainActor.self)]),
    ]
)
