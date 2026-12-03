// swift-tools-version: 6.2
import PackageDescription

// The GPU package's memory over the kernel's memory manager (Tarwin section
// 22.2): the word a fence's timeline value lives in, pinned in a Memory
// object of `TarwinMM`, and a shared-virtual GPU address space over the
// process's own mappings (section 22.1 rule 3). It is a package of its own because tarwin-gpu and
// its kernel join do not depend on the memory manager.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinGPUMemory", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinGPUMemory", targets: ["TarwinGPUMemory"])],
  dependencies: [
    .package(name: "TarwinGPUKernel", path: "../gpu-kernel"),
    .package(name: "TarwinMM", path: "../../tarwin-mm"),
    .package(name: "tarwin-gpu", path: ".."),
    .package(path: "../../tarwin-device"),
    .package(path: "../../tarwin-object"),
  ],
  targets: [
    .target(
      name: "TarwinGPUMemory",
      dependencies: [
        .product(name: "TarwinGPUKernel", package: "TarwinGPUKernel"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinGPU", package: "tarwin-gpu"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinGPUMemoryTests",
      dependencies: [
        "TarwinGPUMemory",
        .product(name: "TarwinGPUKernel", package: "TarwinGPUKernel"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinGPU", package: "tarwin-gpu"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ]),
  ])
