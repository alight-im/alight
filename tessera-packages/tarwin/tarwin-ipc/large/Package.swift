// swift-tools-version: 6.2
import PackageDescription

// Large channel messages over the kernel's memory manager (Tarwin section
// 16.1): production wiring for copy-on-write payload captures, the
// transfer-aware receive path, and the serialization edge that keeps the
// memory lock outside channel locks. It is a package of its own because
// tarwin-ipc and its kernel join do not depend on the memory manager.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinIPCLarge", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinIPCLarge", targets: ["TarwinIPCLarge"])],
  dependencies: [
    .package(path: "../../tarwin-ipc"),
    .package(name: "TarwinIPCKernel", path: "../kernel"),
    .package(name: "TarwinChannelCalls", path: "../../tarwin-syscall/channel-calls"),
    .package(name: "TarwinProviders", path: "../../tarwin-syscall/providers"),
    .package(path: "../../tarwin-syscall"),
    .package(path: "../../tarwin-object"),
    .package(name: "TarwinMM", path: "../../tarwin-mm"),
    .package(name: "TarwinMMCalls", path: "../../tarwin-mm/calls"),
    .package(name: "TarwinMemoryKernel", path: "../../tarwin-mm/memory-kernel"),
  ],
  targets: [
    .target(
      name: "TarwinIPCLarge",
      dependencies: [
        .product(name: "TarwinIPCChannels", package: "tarwin-ipc"),
        .product(name: "TarwinIPCObservers", package: "tarwin-ipc"),
        .product(name: "TarwinChannelCalls", package: "TarwinChannelCalls"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinMMCalls", package: "TarwinMMCalls"),
        .product(name: "TarwinMMChannelTransfers", package: "TarwinMMCalls"),
        .product(name: "TarwinMemoryKernel", package: "TarwinMemoryKernel"),
        .product(name: "TarwinIPCKernel", package: "TarwinIPCKernel"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinIPCLargeTests",
      dependencies: [
        "TarwinIPCLarge",
        .product(name: "TarwinIPCChannels", package: "tarwin-ipc"),
        .product(name: "TarwinIPCObservers", package: "tarwin-ipc"),
        .product(name: "TarwinChannelCalls", package: "TarwinChannelCalls"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinIPCKernel", package: "TarwinIPCKernel"),
      ]),
  ])
