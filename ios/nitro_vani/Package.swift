// swift-tools-version: 5.9
import PackageDescription

// One C/C++ target per Nitro module — the generated Swift bridges import
// Vani<Module>Cpp for the Dart C API types used by @nitroNativeAsync stubs.
// dart_api_dl.c is compiled ONCE (in VaniProcessorCpp) to avoid duplicate
// symbol definitions of the Dart_*_DL function pointers.
//
// VaniSpeechCpp links a vendored whisper.cpp xcframework (device + simulator
// arm64) for real speech-to-text. Regenerate it with
// scripts/build_whisper_apple.sh ios after scripts/fetch_whisper.sh.
let package = Package(
  name: "nitro_vani",
  platforms: [.iOS(.v13)],
  products: [
    .library(name: "nitro-vani", targets: ["nitro_vani"])
  ],
  dependencies: [
    .package(name: "FlutterFramework", path: "../FlutterFramework"),
  ],
  // Nitro 0.7 bridges include nitro_completion_batch.h / nitro_background.h /
  // nitro_worker_pool.h, which `nitrogen link` only copies into Sources/NitroVaniCpp/include.
  targets: [
    .target(
      name: "VaniPermissionCpp",
      path: "Sources/VaniPermissionCpp",
      publicHeadersPath: "include",
      cxxSettings: [.headerSearchPath("include"), .headerSearchPath("../NitroVaniCpp/include"), .unsafeFlags(["-std=c++17"])]
    ),
    .target(
      name: "VaniAudioCpp",
      path: "Sources/VaniAudioCpp",
      publicHeadersPath: "include",
      cxxSettings: [.headerSearchPath("include"), .headerSearchPath("../NitroVaniCpp/include"), .unsafeFlags(["-std=c++17"])]
    ),
    .binaryTarget(name: "whisper", path: "whisper.xcframework"),
    .target(
      name: "VaniSpeechCpp",
      dependencies: ["whisper"],
      path: "Sources/VaniSpeechCpp",
      publicHeadersPath: "include",
      cxxSettings: [
        .headerSearchPath("include"), .headerSearchPath("../NitroVaniCpp/include"),
        .define("VANI_WHISPER"),
        .unsafeFlags(["-std=c++17"]),
      ],
      linkerSettings: [.linkedFramework("Accelerate")]
    ),
    .target(
      name: "VaniProcessorCpp",
      path: "Sources/VaniProcessorCpp",
      publicHeadersPath: "include",
      cxxSettings: [.headerSearchPath("include"), .headerSearchPath("../NitroVaniCpp/include"), .unsafeFlags(["-std=c++17"])]
    ),
    .target(
      name: "nitro_vani",
      dependencies: [
        "VaniPermissionCpp",
        "VaniAudioCpp",
        "VaniProcessorCpp",
        "VaniSpeechCpp",
        .product(name: "FlutterFramework", package: "FlutterFramework"),
      ],
      path: "Sources/NitroVani"
    ),
  ]
)
