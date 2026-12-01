// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "GitDeck",
    platforms: [.macOS(.v14)],
    targets: [
        // Git process runner, parsers, patch builder, scanner and file watcher. No UI.
        .target(name: "GitDeckCore", path: "Sources/GitDeckCore"),
        .executableTarget(name: "GitDeck", dependencies: ["GitDeckCore"], path: "Sources/GitDeck"),
        .testTarget(name: "GitDeckTests", dependencies: ["GitDeckCore"], path: "Tests/GitDeckTests"),
    ]
)
