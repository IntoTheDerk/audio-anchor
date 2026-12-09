// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "AudioAnchor",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "AudioAnchorCore",
            targets: ["AudioAnchorCore"]
        ),
        .executable(
            name: "AudioAnchor",
            targets: ["AudioAnchor"]
        )
    ],
    targets: [
        .target(
            name: "AudioAnchorCore"
        ),
        .executableTarget(
            name: "AudioAnchor",
            dependencies: ["AudioAnchorCore"],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .testTarget(
            name: "AudioAnchorCoreTests",
            dependencies: ["AudioAnchorCore"]
        )
    ]
)
