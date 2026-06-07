// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Maya",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "Maya", targets: ["MayaApp"]),
    ],
    dependencies: [],
    targets: [
        .executableTarget(
            name: "MayaApp",
            dependencies: [],
            path: "Sources/MayaApp",
            exclude: ["Assets.xcassets"]
        ),
    ]
)
