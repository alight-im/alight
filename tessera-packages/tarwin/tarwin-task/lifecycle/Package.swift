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
    .package(name: "TarwinTaskProtocol", path: ".."),
    .package(path: "../../kcore"),
    .package(path: "../../tarwin-arch-aarch64"),
    .package(path: "../../tarwin-arch-x64"),
    .package(path: "../../tarwin-arch-rv64"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-sync"),
    .package(path: "../../tarwin-sched"),
    .package(path: "../../tarwin-mm"),
    .package(path: "../../tarwin-loader"),
    .package(path: "../../tarwin-syscall"),
    .package(name: "TarwinSyscallEdge", path: "../../tarwin-syscall/edge"),
    .package(name: "TarwinDiagnosticsKernel", path: "../../tarwin-syscall/diagnostics"),
    .package(name: "TarwinTrace", path: "../../tarwin-trace"),
    .package(name: "TarwinProviders", path: "../../tarwin-syscall/providers"),
    .package(name: "TarwinMemoryKernel", path: "../../tarwin-mm/memory-kernel"),
    .package(name: "TarwinMMVirt", path: "../../tarwin-mm/virt"),
    .package(name: "TarwinLaunchKernel", path: "../../tarwin-syscall/launch"),
    .package(name: "TarwinIPC", path: "../../tarwin-ipc"),
    .package(name: "TarwinDevice", path: "../../tarwin-device"),
  ],
  targets: [
    .target(
      name: "TarwinTaskLifecycle",
      dependencies: [
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinTaskCore", package: "TarwinTaskProtocol"),
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinSyscallExact", package: "TarwinSyscallEdge"),
        .product(name: "TarwinDiagnosticsKernel", package: "TarwinDiagnosticsKernel"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "TarwinLoader", package: "tarwin-loader"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinMemoryKernel", package: "TarwinMemoryKernel"),
        .product(name: "TarwinMMVirt", package: "TarwinMMVirt"),
        .product(name: "TarwinLaunchKernel", package: "TarwinLaunchKernel"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinTaskLifecycleTests",
      dependencies: [
        "TarwinTaskLifecycle",
        .product(name: "TarwinDiagnosticsKernel", package: "TarwinDiagnosticsKernel"),
        .product(name: "TarwinTrace", package: "TarwinTrace"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinLoader", package: "tarwin-loader"),
        .product(name: "TarwinIPC", package: "TarwinIPC"),
        .product(name: "TarwinIoCompletion", package: "TarwinDevice"),
      ]),
  ])
