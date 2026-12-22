// swift-tools-version: 6.2
import Foundation
import PackageDescription

// SwiftPM rejects a missing test directory; the gem omits Tests.
let tests: [Target] = FileManager.default.fileExists(atPath: Context.packageDirectory + "/Tests/VoiceCoreTests")
    ? [.testTarget(name: "VoiceCoreTests", dependencies: ["VoiceCore"])] : []
let package = Package(
    name: "wrangle-voice", platforms: [.macOS(.v26)],
    products: [.library(name: "VoiceCore", targets: ["VoiceCore"]),
               .executable(name: "wrangle-voice", targets: ["wrangle-voice"])],
    targets: [.target(name: "VoiceCore"), .executableTarget(name: "wrangle-voice", dependencies: ["VoiceCore"])] + tests
)
