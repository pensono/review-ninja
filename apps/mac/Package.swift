// swift-tools-version: 6.0
import Foundation
import PackageDescription

// App Store / TestFlight builds omit Sparkle because Apple rejects self-updaters.
let includeSparkle = ProcessInfo.processInfo.environment["REVIEW_NINJA_APPSTORE"] != "1"

var packageDependencies: [Package.Dependency] = [
    .package(path: "Vendor/Highlightr")
]
var appDependencies: [Target.Dependency] = ["ReviewCore", "Highlightr"]

if includeSparkle {
    packageDependencies.append(
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1")
    )
    appDependencies.append(.product(name: "Sparkle", package: "Sparkle"))
}

let package = Package(
    name: "ReviewNinja",
    platforms: [.macOS(.v14)],
    dependencies: packageDependencies,
    targets: [
        // Everything that does not need a window: GitHub access and the diff model.
        .target(name: "ReviewCore"),
        .executableTarget(
            name: "ReviewNinja",
            dependencies: appDependencies,
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "ReviewCoreTests", dependencies: ["ReviewCore", "Highlightr"]),
        .testTarget(name: "ReviewNinjaTests", dependencies: ["ReviewNinja"]),
    ]
)
