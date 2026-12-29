// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Markintosh",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.21"),
    ],
    targets: [
        .target(name: "MarkdownCore", dependencies: ["ZIPFoundation"]),
        .executableTarget(name: "Markintosh", dependencies: ["MarkdownCore"]),
        .testTarget(name: "MarkdownCoreTests", dependencies: ["MarkdownCore", "ZIPFoundation"]),
        .testTarget(name: "MarkintoshTests", dependencies: ["Markintosh", "MarkdownCore"]),
    ]
)
