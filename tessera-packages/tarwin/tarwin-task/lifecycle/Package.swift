// swift-tools-version: 6.2
import PackageDescription

// Task lifecycle composition (Tarwin section 11): joins task-space standing
// to memory pressure, frozen-process reclamation and teardown. It sits above
// the call and memory kernels; neither depends back on it.
let package = Package(
  name: "TarwinTaskLifecycle",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinTaskLifecycle", targets: ["TarwinTaskLifecycle"])],
  dependencies: [
    .package(path: "../../kcore"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-sync"),
    .package(path: "../../tarwin-mm"),
    .package(path: "../../tarwin-syscall"),
    .package(name: "TarwinProviders", path: "../../tarwin-syscall/providers"),
    .package(name: "TarwinMemoryKernel", path: "../../tarwin-mm/memory-kernel"),
    .package(name: "TarwinLaunchKernel", path: "../../tarwin-syscall/launch"),
  ],
  targets: [
    .target(
      name: "TarwinTaskLifecycle",
      dependencies: [
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinMemoryKernel", package: "TarwinMemoryKernel"),
        .product(name: "TarwinLaunchKernel", package: "TarwinLaunchKernel"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(name: "TarwinTaskLifecycleTests", dependencies: ["TarwinTaskLifecycle"]),
  ])
