// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "nitro_vani",
  platforms: [.iOS(.v13)],
  products: [
    .library(name: "nitro-vani", targets: ["nitro_vani"])
  ],
  targets: [
    .target(
      name: "NitroVaniCpp",
      path: "Sources/NitroVaniCpp",
      publicHeadersPath: "include",
      cxxSettings: [
        .headerSearchPath("include"),
        .unsafeFlags(["-std=c++17"])
      ]
    ),
    .target(
      name: "nitro_vani",
      dependencies: ["NitroVaniCpp"],
      path: "Sources/NitroVani"
    )
  ]
)
