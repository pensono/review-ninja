// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ReviewNinja",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/raspu/Highlightr.git", from: "2.2.1")
    ],
    targets: [
        // Everything that does not need a window: GitHub access and the diff model.
        .target(name: "ReviewCore"),
        .executableTarget(
            name: "ReviewNinja",
            dependencies: ["ReviewCore", "Highlightr"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "ReviewCoreTests", dependencies: ["ReviewCore"]),
    ]
)
