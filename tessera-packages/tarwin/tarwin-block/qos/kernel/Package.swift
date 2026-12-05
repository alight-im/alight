// swift-tools-version: 6.2
import PackageDescription

// Kernel integration of block I/O QoS enforcement (Tarwin section 20.2):
// the running-thread execution snapshot over the native scheduler and the
// lifecycle standing publication into the process-ceiling projection. It is
// separate from `TarwinBlockQos` because that package deliberately names only
// the enforcement boundary, while this one binds the kernel's scheduler and
// job-standing representations.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinBlockQosKernel", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinBlockQosKernel", targets: ["TarwinBlockQosKernel"])],
  dependencies: [
    .package(name: "TarwinBlockQos", path: ".."),
    .package(path: "../../../tarwin-object"),
    .package(path: "../../../tarwin-sched"),
    .package(name: "TarwinSchedKernel", path: "../../../tarwin-sched/sched-kernel"),
    .package(name: "TarwinProviders", path: "../../../tarwin-syscall/providers"),
    .package(path: "../../../tarwin-time"),
  ],
  targets: [
    .target(
      name: "TarwinBlockQosKernel",
      dependencies: [
        .product(name: "TarwinBlockQos", package: "TarwinBlockQos"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinSchedKernel", package: "TarwinSchedKernel"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
      ], swiftSettings: [.strictMemorySafety(), .enableExperimentalFeature("RawLayout")]),
    .testTarget(
      name: "TarwinBlockQosKernelTests",
      dependencies: [
        "TarwinBlockQosKernel",
        .product(name: "TarwinBlockQos", package: "TarwinBlockQos"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinSchedKernel", package: "TarwinSchedKernel"),
        .product(name: "TarwinTime", package: "tarwin-time"),
      ], path: "tests/TarwinBlockQosKernelTests"),
  ])
