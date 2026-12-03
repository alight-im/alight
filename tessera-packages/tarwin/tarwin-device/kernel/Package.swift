// swift-tools-version: 6.2
import PackageDescription

// The kernel-profile owner of device slot objects (Tarwin section 19.2): it
// joins the tarwin-device registry and slot providers to the native kernel's
// call context. It is a package of its own because tarwin-device is below
// the call context's packages.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinDeviceKernel", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinDeviceKernel", targets: ["TarwinDeviceKernel"])],
  dependencies: [
    .package(name: "TarwinDevice", path: ".."),
    .package(name: "TarwinSyscall", path: "../../tarwin-syscall"),
    .package(name: "TarwinProviders", path: "../../tarwin-syscall/providers"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-sync"),
  ],
  targets: [
    .target(
      name: "TarwinDeviceKernel",
      dependencies: [
        .product(name: "TarwinDevice", package: "TarwinDevice"),
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinDeviceKernelTests",
      dependencies: [
        "TarwinDeviceKernel",
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinSyncCalls", package: "TarwinProviders"),
      ]),
  ])
