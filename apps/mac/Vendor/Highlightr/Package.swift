// swift-tools-version:5.9

import PackageDescription

// Highlightr 2.3.0 (https://github.com/raspu/Highlightr), with only the themes the app uses, changed to find its
// resources in an app's Contents/Resources: code signing refuses the bundle root, where SwiftPM looks for them.
let package = Package(
    name: "Highlightr",
    platforms: [.macOS(.v10_13)],
    products: [.library(name: "Highlightr", targets: ["Highlightr"])],
    targets: [
        .target(
            name: "Highlightr",
            resources: [
                .process("Resources/highlight.min.js"),
                .process("Resources/xcode.min.css"),
                .process("Resources/xcode-dark.min.css"),
            ]
        )
    ]
)
