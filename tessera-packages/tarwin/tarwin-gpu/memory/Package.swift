// swift-tools-version: 6.2
import PackageDescription

// KMetal GPU memory management over the kernel memory manager (Tarwin
// section 22.1 and section 22.7): device-local memory represented as
// physical Memory objects, validation of the exact Memory/DmaBuffer/IOMMU
// composition, and the access-rights bridge used for linear KMetal buffers.
// It is a package of its own because neither tarwin-gpu nor its kernel join
// depends on the memory manager, and the memory manager does not know the
// GPU driver contract.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinGPUMemoryObjects",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinGPUMemoryObjects", targets: ["TarwinGPUMemoryObjects"])
  ],
  dependencies: [
    .package(name: "tarwin-gpu", path: ".."),
    .package(name: "TarwinKMetal", path: "../kmetal-driver"),
    .package(name: "TarwinMM", path: "../../tarwin-mm"),
    .package(path: "../../tarwin-device"),
    .package(path: "../../tarwin-object"),
  ],
  targets: [
    .target(
      name: "TarwinGPUMemoryObjects",
      dependencies: [
        .product(name: "TarwinGPU", package: "tarwin-gpu"),
        .product(name: "TarwinKMetal", package: "TarwinKMetal"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinGPUMemoryObjectsTests",
      dependencies: [
        "TarwinGPUMemoryObjects",
        .product(name: "TarwinGPU", package: "tarwin-gpu"),
        .product(name: "TarwinKMetal", package: "TarwinKMetal"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ]),
  ])
