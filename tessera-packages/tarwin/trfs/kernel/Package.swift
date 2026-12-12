// swift-tools-version: 6.2
import PackageDescription

// The kernel-profile owner of the Node, File and Watch objects of a mounted
// TRFS volume (Tarwin section 20.4): it joins TRFS's namespace to the native
// kernel's call context. It is a package of its own because it needs the
// call context's packages, which TRFS itself does not.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TRFSKernel", platforms: [.macOS(.v26)],
  products: [.library(name: "TRFSKernel", targets: ["TRFSKernel"])],
  dependencies: [
    .package(name: "TRFS", path: ".."),
    .package(name: "TarwinSyscall", path: "../../tarwin-syscall"),
    .package(name: "TarwinProviders", path: "../../tarwin-syscall/providers"),
    .package(name: "TarwinDevice", path: "../../tarwin-device"),
    .package(name: "TarwinIPC", path: "../../tarwin-ipc"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-sync"),
    .package(name: "TarwinMM", path: "../../tarwin-mm"),
    .package(name: "TarwinMMReclaim", path: "../../tarwin-mm/reclaim"),
    .package(name: "TarwinMMVirt", path: "../../tarwin-mm/virt"),
    .package(name: "KCore", path: "../../kcore"),
  ],
  targets: [
    .target(
      name: "TRFSKernel",
      dependencies: [
        .product(name: "TRFS", package: "TRFS"),
        .product(name: "TarwinFsWire", package: "TRFS"),
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinIoCompletion", package: "TarwinDevice"),
        .product(name: "TarwinIPC", package: "TarwinIPC"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinMMReclaim", package: "TarwinMMReclaim"),
        .product(name: "TarwinMMVirt", package: "TarwinMMVirt"),
        .product(name: "TarwinMMVirtReclaim", package: "TarwinMMVirt"),
        .product(name: "KCore", package: "KCore"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TRFSKernelTests",
      dependencies: [
        "TRFSKernel",
        .product(name: "TRFS", package: "TRFS"),
        .product(name: "TarwinFsWire", package: "TRFS"),
        .product(name: "TarwinDevice", package: "TarwinDevice"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinMMReclaim", package: "TarwinMMReclaim"),
        .product(name: "TarwinMMVirt", package: "TarwinMMVirt"),
        .product(name: "TarwinMMVirtReclaim", package: "TarwinMMVirt"),
        .product(name: "KCore", package: "KCore"),
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyncCalls", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinIoCompletion", package: "TarwinDevice"),
        .product(name: "TarwinIPC", package: "TarwinIPC"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ]),
  ])
