// swift-tools-version: 6.2
import PackageDescription

// The kernel-profile owner of PerformanceSession objects and of the four
// performance-session system calls (Tarwin section 28.3): it joins the
// session object of tarwin-trace and the counters of tarwin-trace/counters
// to the native kernel's call context. It is a package of its own because
// the counters are below the call context's packages; its folder is not
// named `kernel` because SwiftPM identifies a local package by its folder
// name and other packages' `kernel` folders are linked into the same image.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinCounterKernel", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinCounterKernel", targets: ["TarwinCounterKernel"])],
  dependencies: [
    .package(name: "counters", path: ".."),
    .package(name: "tarwin-trace", path: "../.."),
    .package(name: "TarwinSyscall", path: "../../../tarwin-syscall"),
    .package(name: "TarwinProviders", path: "../../../tarwin-syscall/providers"),
    .package(path: "../../../tarwin-object"),
    .package(path: "../../../tarwin-sync"),
  ],
  targets: [
    .target(
      name: "TarwinCounterKernel",
      dependencies: [
        .product(name: "TarwinCounters", package: "counters"),
        .product(name: "TarwinCounterCalls", package: "counters"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinCounterKernelTests",
      dependencies: [
        "TarwinCounterKernel",
        .product(name: "TarwinCounters", package: "counters"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyncCalls", package: "TarwinProviders"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ]),
  ])
