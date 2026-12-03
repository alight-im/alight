// swift-tools-version: 6.2
import PackageDescription

// The kernel-profile owner of Stream objects (Tarwin section 31, "Device
// streams"; LibTessera section 16): the rings between the service or driver
// producing a stream and its client, joined to the native kernel's call
// context. It is a package of its own because it needs the completion-port
// packages, which the call kernel itself does not.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinStreamKernel", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinStreamKernel", targets: ["TarwinStreamKernel"])],
  dependencies: [
    .package(name: "TarwinSyscall", path: ".."),
    .package(name: "TarwinProviders", path: "../providers"),
    .package(name: "TarwinDevice", path: "../../tarwin-device"),
    .package(name: "TarwinIPC", path: "../../tarwin-ipc"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-sync"),
  ],
  targets: [
    .target(
      name: "TarwinStreamKernel",
      dependencies: [
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinIoCompletion", package: "TarwinDevice"),
        .product(name: "TarwinIPC", package: "TarwinIPC"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinStreamKernelTests",
      dependencies: [
        "TarwinStreamKernel",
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
