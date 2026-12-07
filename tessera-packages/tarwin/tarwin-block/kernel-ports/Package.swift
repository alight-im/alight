// swift-tools-version: 6.2
import PackageDescription

// The kernel-profile completion-port provider of the block layer (Tarwin
// section 20.1): it joins the block scheduler's `IoPorts` boundary to the
// native kernel's real port objects. It is a package of its own because the
// port-object owner depends on the call and scheduler packages, while the
// block scheduler itself remains independent of them. Tarwin section 8.1
// rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinBlockKernel", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinBlockKernel", targets: ["TarwinBlockKernel"])],
  dependencies: [
    .package(name: "TarwinBlock", path: ".."),
    .package(name: "TarwinBlockQos", path: "../qos"),
    .package(path: "../../tarwin-device"),
    .package(path: "../../tarwin-ipc"),
    .package(name: "TarwinIPCKernel", path: "../../tarwin-ipc/kernel"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-sync"),
    .package(name: "TarwinProviders", path: "../../tarwin-syscall/providers"),
  ],
  targets: [
    .target(
      name: "TarwinBlockKernel",
      dependencies: [
        .product(name: "TarwinBlock", package: "TarwinBlock"),
        .product(name: "TarwinBlockQos", package: "TarwinBlockQos"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinIoCompletion", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinIPCObservers", package: "tarwin-ipc"),
        .product(name: "TarwinIPCKernel", package: "TarwinIPCKernel"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinBlockKernelTests",
      dependencies: [
        "TarwinBlockKernel",
        .product(name: "TarwinBlock", package: "TarwinBlock"),
        .product(name: "TarwinBlockDriver", package: "TarwinBlock"),
        .product(name: "TarwinBlockWire", package: "TarwinBlock"),
        .product(name: "TarwinBlockQos", package: "TarwinBlockQos"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinIoCompletion", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinIPCObservers", package: "tarwin-ipc"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ], path: "tests/TarwinBlockKernelTests"),
  ])
