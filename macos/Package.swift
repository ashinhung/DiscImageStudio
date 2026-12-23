// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "DiscImageStudioMac",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "DiscStudioKit", targets: ["DiscStudioKit"]),
        .library(name: "DiscBurnEngine", targets: ["DiscBurnEngine"]),
        .library(name: "DiscCanvasKit", targets: ["DiscCanvasKit"]),
        .executable(name: "DiscImageStudio", targets: ["DiscImageStudioApp"]),
    ],
    targets: [
        .target(
            name: "DiscStudioKit",
            dependencies: [],
            path: "Sources/DiscStudioKit"
        ),
        .target(
            name: "DiscBurnEngine",
            dependencies: ["DiscStudioKit"],
            path: "Sources/DiscBurnEngine",
            linkerSettings: [
                .linkedFramework("DiscRecording"),
                .linkedFramework("IOKit"),
                .linkedFramework("DiskArbitration"),
            ]
        ),
        .target(
            name: "DiscCanvasKit",
            dependencies: ["DiscStudioKit"],
            path: "Sources/DiscCanvasKit",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("QuartzCore"),
            ]
        ),
        .executableTarget(
            name: "DiscImageStudioApp",
            dependencies: [
                "DiscStudioKit",
                "DiscBurnEngine",
                "DiscCanvasKit",
            ],
            path: "Sources/DiscImageStudioApp",
            resources: [
                .process("Resources"),
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("QuickLookUI"),
            ]
        ),
        .testTarget(
            name: "DiscStudioKitTests",
            dependencies: ["DiscStudioKit", "DiscBurnEngine"],
            path: "Tests/DiscStudioKitTests"
        ),
    ]
)
