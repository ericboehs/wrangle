// swift-tools-version: 6.2
import Foundation
import PackageDescription

// SwiftPM rejects a missing test directory; the gem omits Tests.
let tests: [Target] = FileManager.default.fileExists(atPath: Context.packageDirectory + "/Tests/VoiceCoreTests")
    ? [.testTarget(name: "VoiceCoreTests", dependencies: ["VoiceCore", "wrangle-voice"])] : []
let package = Package(
    name: "wrangle-voice", platforms: [.macOS(.v26)],
    products: [.library(name: "VoiceCore", targets: ["VoiceCore"]),
               .executable(name: "wrangle-voice", targets: ["wrangle-voice"])],
    // Parakeet Ultra. Pinned exactly; no traits, so the text-normalization engine, TTS and diarization stay out.
    dependencies: [.package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: [])],
    targets: [.target(name: "VoiceCore"),
              .target(name: "CEcho", cSettings: [
                  .headerSearchPath("vendor/webrtc-audio-processing-2.1/webrtc"),
                  .headerSearchPath("vendor/abseil-cpp-20240722.1"),
                  .define("WEBRTC_MAC"), .define("WEBRTC_POSIX"), .define("WEBRTC_ARCH_ARM64"),
                  .define("WEBRTC_APM_DEBUG_DUMP", to: "0"), .define("WEBRTC_LIBRARY_IMPL"), .define("NDEBUG")
              ], linkerSettings: [.linkedFramework("Accelerate"), .linkedFramework("CoreFoundation")]),
              .executableTarget(name: "wrangle-voice", dependencies: [
                  "VoiceCore", "CEcho", .product(name: "FluidAudio", package: "FluidAudio"),
              ])] + tests,
    cxxLanguageStandard: .cxx17
)
