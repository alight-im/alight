// swift-tools-version: 6.2
import PackageDescription

// DMA's pins over the kernel's memory manager (Tarwin section 19.4 rule 2):
// the pages of a Memory object range a `DmaBuffer` maps, pinned in
// `TarwinMM`. It is a package of its own because tarwin-device and its
// kernel join do not depend on the memory manager.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinDeviceMemory", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinDeviceMemory", targets: ["TarwinDeviceMemory"])],
  dependencies: [
    .package(name: "TarwinDeviceKernel", path: "../kernel"),
    .package(name: "TarwinDevice", path: ".."),
    .package(name: "TarwinMM", path: "../../tarwin-mm"),
    .package(path: "../../tarwin-object"),
  ],
  targets: [
    .target(
      name: "TarwinDeviceMemory",
      dependencies: [
        .product(name: "TarwinDeviceKernel", package: "TarwinDeviceKernel"),
        .product(name: "TarwinDevice", package: "TarwinDevice"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinDeviceMemoryTests",
      dependencies: [
        "TarwinDeviceMemory",
        .product(name: "TarwinDeviceKernel", package: "TarwinDeviceKernel"),
        .product(name: "TarwinDevice", package: "TarwinDevice"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ]),
  ])
