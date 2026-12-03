// swift-tools-version: 6.2
import PackageDescription

// The GPU package's memory over the kernel's memory manager (Tarwin section
// 22.2): the word a fence's timeline value lives in, pinned in a Memory
// object of `TarwinMM`. It is a package of its own because tarwin-gpu and
// its kernel join do not depend on the memory manager.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinGPUMemory", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinGPUMemory", targets: ["TarwinGPUMemory"])],
  dependencies: [
    .package(name: "TarwinGPUKernel", path: "../gpu-kernel"),
    .package(name: "TarwinMM", path: "../../tarwin-mm"),
  ],
  targets: [
    .target(
      name: "TarwinGPUMemory",
      dependencies: [
        .product(name: "TarwinGPUKernel", package: "TarwinGPUKernel"),
        .product(name: "TarwinMM", package: "TarwinMM"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinGPUMemoryTests",
      dependencies: [
        "TarwinGPUMemory",
        .product(name: "TarwinGPUKernel", package: "TarwinGPUKernel"),
        .product(name: "TarwinMM", package: "TarwinMM"),
      ]),
  ])
