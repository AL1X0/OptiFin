// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OptiFin",
    platforms: [.macOS(.v12)],
    products: [
        .library(name: "OptiFinCore", targets: ["OptiFinCore"]),
        .executable(name: "OptiFin", targets: ["OptiFin"]),
    ],
    targets: [
        .target(
            name: "OptiFinCore",
            path: "Sources/OptiFinCore"
        ),
        .target(
            name: "OptiFinMpv",
            path: "Sources/OptiFinMpv",
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("Vendor/mpv-include"),
                .headerSearchPath("../../Vendor/mpv-include"),
            ],
            linkerSettings: [
                .unsafeFlags(["-L", "Vendor/mpv-lib"]),
                .linkedLibrary("mpv.2"),
            ]
        ),
        .executableTarget(
            name: "OptiFin",
            dependencies: ["OptiFinCore", "OptiFinMpv"],
            path: "Sources/OptiFin",
            cSettings: [
                .headerSearchPath("../../Vendor/mpv-include"),
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Security"),
                .linkedFramework("MediaPlayer"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVKit"),
                .linkedFramework("IOKit"),
                .unsafeFlags([
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path",
                ]),
            ]
        ),
        .testTarget(
            name: "OptiFinCoreTests",
            dependencies: ["OptiFinCore"],
            path: "Tests/OptiFinCoreTests"
        ),
    ]
)
