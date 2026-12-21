// swift-tools-version:6.0
import PackageDescription

// The RFB client behind `wrangle vnc`: BotsunVNC's Foundation-only core, vendored, plus a TCP
// transport, VNC password authentication and the `wrangle-vnc` command-line surface.
let optimized: [SwiftSetting] = [.unsafeFlags(["-O"], .when(configuration: .debug))]

let package = Package(
    name: "wrangle-vnc",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "VNCCore", targets: ["VNCCore"]),
        .executable(name: "wrangle-vnc", targets: ["wrangle-vnc"])
    ],
    targets: [
        // Optimized even in a Debug build: the decoders move millions of pixels per frame.
        .target(name: "VNCCore", swiftSettings: optimized),
        .executableTarget(name: "wrangle-vnc", dependencies: ["VNCCore"], swiftSettings: optimized),
        .testTarget(
            name: "VNCCoreTests",
            dependencies: ["VNCCore"],
            resources: [.copy("Fixtures")]
        )
    ]
)
