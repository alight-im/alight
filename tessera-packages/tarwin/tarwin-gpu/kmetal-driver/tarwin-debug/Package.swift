// swift-tools-version: 6.2
import PackageDescription

// Kernel-authoritative KMetal shader debugging on Tarwin (Tarwin.md section
// 22.10): composition between the kernel-facing program, context and
// inspection rules and the family-independent KMetal debug table. A package
// of its own so the driver contract core stays free of Tarwin process and
// job proof types.
let package = Package(
  name: "TarwinKMetalDebugging",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinKMetalDebugging", targets: ["TarwinKMetalDebugging"])],
  dependencies: [
    .package(name: "TarwinKMetal", path: ".."),
    .package(name: "TarwinGPU", path: "../.."),
    .package(path: "../../../tarwin-object"),
  ],
  targets: [
    .target(
      name: "TarwinKMetalDebugging",
      dependencies: [
        .product(name: "TarwinKMetal", package: "TarwinKMetal"),
        .product(name: "TarwinGPU", package: "TarwinGPU"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ]),
    .testTarget(
      name: "TarwinKMetalDebuggingTests",
      dependencies: [
        "TarwinKMetalDebugging",
        .product(name: "TarwinKMetal", package: "TarwinKMetal"),
        .product(name: "TarwinGPU", package: "TarwinGPU"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ]),
  ]
)
