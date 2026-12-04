// swift-tools-version: 6.2
import PackageDescription

// The kernel-profile owner of WorkInterval objects (Tarwin sections 9.2 and
// 12.4): the groups of threads that work to a periodic deadline, joined to
// the native kernel's call context. It is a package of its own because it
// needs the scheduler's package, which the call kernel itself does not.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinWorkIntervalKernel", platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinWorkIntervalKernel", targets: ["TarwinWorkIntervalKernel"])
  ],
  dependencies: [
    .package(name: "TarwinSyscall", path: ".."),
    .package(name: "TarwinProviders", path: "../providers"),
    .package(name: "TarwinSched", path: "../../tarwin-sched"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-sync"),
  ],
  targets: [
    .target(
      name: "TarwinWorkIntervalKernel",
      dependencies: [
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinSched", package: "TarwinSched"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinWorkIntervalKernelTests",
      dependencies: [
        "TarwinWorkIntervalKernel",
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyncCalls", package: "TarwinProviders"),
        .product(name: "TarwinSched", package: "TarwinSched"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ]),
  ])
