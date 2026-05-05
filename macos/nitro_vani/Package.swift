// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "nitro_vani",
    platforms: [.macOS(.v10_15)],
    products: [
        .library(name: "nitro-vani", targets: ["nitro_vani"]),
    ],
    targets: [
        // C/C++ bridge — SPM requires Swift and C++ in separate targets.
        // nitro headers (nitro.h, dart_api_dl.h …) are copied into include/
        // by `nitrogen link`, so no extra header search path is needed.
        .target(
            name: "NitroVaniCpp",
            path: "Sources/NitroVaniCpp",
            publicHeadersPath: "include",
            cxxSettings: [
                .headerSearchPath("include"),
                .unsafeFlags(["-std=c++17"])
            ]
        ),
        // Swift implementation + generated bridge.
        .target(
            name: "nitro_vani",
            dependencies: ["NitroVaniCpp"],
            path: "Sources/NitroVani"
        ),
    ]
)
