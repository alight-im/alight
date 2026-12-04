// swift-tools-version: 6.2
import PackageDescription

// The kernel-profile owner of fence objects (Tarwin section 22.2): it joins
// the tarwin-gpu fence pool to the native kernel's call context and to the
// device slots of tarwin-device. It is a package of its own because
// tarwin-gpu is below the call context's packages. Its folder is not named
// `kernel` because SwiftPM identifies a local package by its folder name and
// this one depends on tarwin-device's `kernel`.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinGPUKernel", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinGPUKernel", targets: ["TarwinGPUKernel"])],
  dependencies: [
    .package(name: "tarwin-gpu", path: ".."),
    .package(path: "../../tarwin-device"),
    .package(path: "../../tarwin-device/kernel"),
    .package(name: "TarwinSyscall", path: "../../tarwin-syscall"),
    .package(name: "TarwinProviders", path: "../../tarwin-syscall/providers"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-sync"),
    // Tests only: the KMetal driver contract's exported shared event against the kernel's fences.
    .package(name: "TarwinKMetal", path: "../kmetal-driver"),
  ],
  targets: [
    .target(
      name: "TarwinGPUKernel",
      dependencies: [
        .product(name: "TarwinGPU", package: "tarwin-gpu"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinDeviceKernel", package: "kernel"),
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinGPUKernelTests",
      dependencies: [
        "TarwinGPUKernel",
        .product(name: "TarwinGPU", package: "tarwin-gpu"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinDeviceKernel", package: "kernel"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinSyncCalls", package: "TarwinProviders"),
        .product(name: "TarwinKMetal", package: "TarwinKMetal"),
      ]),
  ])
