// swift-tools-version: 6.2
import PackageDescription

// Lifecycle-worker integration of block I/O QoS enforcement. The enforcement
// package deliberately names only its projection boundary and the kernel
// package binds scheduler/job state; this leaf package is where the lifecycle
// worker's single policy-consumer edge is joined to that projection without
// making either lower layer depend on the other.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinBlockQosLifecycle",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinBlockQosLifecycle", targets: ["TarwinBlockQosLifecycle"])
  ],
  dependencies: [
    .package(name: "TarwinBlockQos", path: ".."),
    .package(name: "TarwinTaskLifecycle", path: "../../../tarwin-task/lifecycle"),
  ],
  targets: [
    .target(
      name: "TarwinBlockQosLifecycle",
      dependencies: [
        .product(name: "TarwinBlockQos", package: "TarwinBlockQos"),
        .product(name: "TarwinTaskLifecycle", package: "TarwinTaskLifecycle"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinBlockQosLifecycleTests",
      dependencies: [
        "TarwinBlockQosLifecycle",
        .product(name: "TarwinBlockQos", package: "TarwinBlockQos"),
        .product(name: "TarwinTaskLifecycle", package: "TarwinTaskLifecycle"),
      ], path: "tests/TarwinBlockQosLifecycleTests"),
  ])
