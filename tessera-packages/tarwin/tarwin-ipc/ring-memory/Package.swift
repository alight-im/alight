// swift-tools-version: 6.2
import PackageDescription

// A port's rings over the kernel's memory manager (Tarwin section 10.5 rule
// 1): the range of a Memory object of `TarwinMM` that a ring-backed port
// shares with its process, pinned and mapped in the kernel. It is a package
// of its own because tarwin-ipc and its kernel join do not depend on the
// memory manager.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinIPCMemory", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinIPCMemory", targets: ["TarwinIPCMemory"])],
  dependencies: [
    .package(name: "TarwinIPCKernel", path: "../kernel"),
    .package(path: "../../kcore"),
    .package(name: "TarwinMM", path: "../../tarwin-mm"),
    .package(name: "TarwinMemoryKernel", path: "../../tarwin-mm/memory-kernel"),
    .package(path: "../../tarwin-object"),
    .package(name: "TarwinSyscall", path: "../../tarwin-syscall"),
    .package(name: "TarwinProviders", path: "../../tarwin-syscall/providers"),
    .package(path: "../../tarwin-sync"),
  ],
  targets: [
    .target(
      name: "TarwinIPCMemory",
      dependencies: [
        .product(name: "TarwinIPCKernel", package: "TarwinIPCKernel"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinMemoryKernel", package: "TarwinMemoryKernel"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinIPCMemoryTests",
      dependencies: [
        "TarwinIPCMemory",
        .product(name: "TarwinIPCKernel", package: "TarwinIPCKernel"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinMemoryKernel", package: "TarwinMemoryKernel"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ]),
  ])
