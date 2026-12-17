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
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
    ],
    targets: [
        .target(
            name: "WorkinOnItCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .executableTarget(
            name: "WorkinOnItApp",
            dependencies: [
                "WorkinOnItCore",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            exclude: [
                "Metal/HeliosShaders.metal",
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreServices"),
                .linkedFramework("CoreText"),
                .linkedFramework("IOKit"),
                .linkedFramework("LocalAuthentication"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("QuartzCore"),
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .testTarget(
            name: "WorkinOnItCoreTests",
            dependencies: ["WorkinOnItCore"]
        ),
    ]
)
