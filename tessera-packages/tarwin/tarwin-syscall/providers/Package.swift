// swift-tools-version: 6.2
import PackageDescription

// Tarwin section 8.1 rule 1: every provider module is compiled with strict
// memory safety (decision EX-131).
// Keep the ABI-only package usable by handlers that do not need OS atomics.
let package = Package(
  name: "TarwinProviders", platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinObjectCalls", targets: ["TarwinObjectCalls"]),
    .library(name: "TarwinSyncCalls", targets: ["TarwinSyncCalls"]),
    .library(name: "TarwinKernelCalls", targets: ["TarwinKernelCalls"]),
    .library(name: "TarwinCallKernel", targets: ["TarwinCallKernel"]),
    .library(name: "TarwinTimeKernel", targets: ["TarwinTimeKernel"]),
  ],
  dependencies: [
    .package(name: "TarwinSyscall", path: ".."),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-sync"),
    .package(path: "../../kcore"),
    .package(name: "TarwinTime", path: "../../tarwin-time"),
  ],
  targets: [
    .target(name: "TarwinKernelCalls", dependencies: [
      "TarwinSyncCalls", "TarwinObjectCalls",
      .product(name: "TarwinObject", package: "tarwin-object"),
      .product(name: "TarwinSync", package: "tarwin-sync"),
      .product(name: "TarwinABI", package: "TarwinSyscall"),
      .product(name: "TarwinSyscall", package: "TarwinSyscall"),
      .product(name: "KCore", package: "kcore"),
    ], swiftSettings: [.strictMemorySafety()]),
    .target(name: "TarwinCallKernel", dependencies: [
      "TarwinKernelCalls", "TarwinSyncCalls", "TarwinObjectCalls",
      .product(name: "TarwinObject", package: "tarwin-object"),
      .product(name: "TarwinSync", package: "tarwin-sync"),
      .product(name: "TarwinABI", package: "TarwinSyscall"),
      .product(name: "TarwinSyscall", package: "TarwinSyscall"),
    ], swiftSettings: [.strictMemorySafety()]),
    // The kernel's clocks joined to the call context (Tarwin §10.4, §17.1).
    .target(name: "TarwinTimeKernel", dependencies: [
      "TarwinCallKernel", "TarwinKernelCalls",
      .product(name: "TarwinObject", package: "tarwin-object"),
      .product(name: "TarwinSync", package: "tarwin-sync"),
      .product(name: "TarwinSyscall", package: "TarwinSyscall"),
      .product(name: "TarwinTime", package: "TarwinTime"),
    ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(name: "TarwinCallKernelTests", dependencies: [
      "TarwinCallKernel", "TarwinKernelCalls", "TarwinSyncCalls", "TarwinObjectCalls",
      "TarwinTimeKernel", .product(name: "TarwinTime", package: "TarwinTime"),
    ]),
    .testTarget(name: "TarwinProviderTests", dependencies: ["TarwinKernelCalls", "TarwinSyncCalls"]),
    .target(
      name: "TarwinObjectCalls",
      dependencies: [
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "KCore", package: "kcore"),
      ],
      swiftSettings: [.strictMemorySafety()]),
    .target(
      name: "TarwinSyncCalls",
      dependencies: [
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ],
      swiftSettings: [.strictMemorySafety()]),
  ])
