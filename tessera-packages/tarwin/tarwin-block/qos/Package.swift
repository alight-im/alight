// swift-tools-version: 6.2
import PackageDescription

// Block-layer I/O QoS enforcement (Tarwin section 20.2): the resolution of
// the issuing thread's class under its job's I/O ceiling for the kernel's
// own block client, and the stamping rule for kernel-mediated client work.
// It is a package of its own because the scheduler (`tarwin-block`) takes a
// command's class as given: who may put which class on a command is the
// enforcement question, and it is answered above the scheduler, where the
// thread and its job are known.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinBlockQos", platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinBlockQos", targets: ["TarwinBlockQos"])
  ],
  dependencies: [
    .package(name: "TarwinBlock", path: ".."),
    .package(name: "tarwin-device", path: "../../tarwin-device"),
    .package(name: "tarwin-ipc", path: "../../tarwin-ipc"),
  ],
  targets: [
    .target(
      name: "TarwinBlockQos",
      dependencies: [
        .product(name: "TarwinBlock", package: "TarwinBlock"),
        .product(name: "TarwinBlockWire", package: "TarwinBlock"),
        .product(name: "TarwinIoCompletion", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinBlockQosTests",
      dependencies: [
        "TarwinBlockQos",
        .product(name: "TarwinBlock", package: "TarwinBlock"),
        .product(name: "TarwinBlockWire", package: "TarwinBlock"),
        .product(name: "TarwinIoCompletion", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], path: "tests/TarwinBlockQosTests"),
  ])
