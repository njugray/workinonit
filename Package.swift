// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "workinonit",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "WorkinOnItCore",
            targets: ["WorkinOnItCore"]
        ),
        .executable(
            name: "WorkinOnIt",
            targets: ["WorkinOnItApp"]
        ),
    ],
    targets: [
        .target(
            name: "WorkinOnItCore"
        ),
        .executableTarget(
            name: "WorkinOnItApp",
            dependencies: ["WorkinOnItCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("IOKit"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("WebKit"),
            ]
        ),
        .testTarget(
            name: "WorkinOnItCoreTests",
            dependencies: ["WorkinOnItCore"]
        ),
    ]
)
