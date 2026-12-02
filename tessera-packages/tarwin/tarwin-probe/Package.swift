// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TarwinProbe",
  products: [
    .library(name: "TarwinProbe", targets: ["TarwinProbe"]),
    .library(name: "TarwinProbeSecurity", targets: ["TarwinProbeSecurity"]),
  ],
  dependencies: [
    .package(path: "../tarwin-security"),
    .package(path: "../tarwin-syscall"),
  ],
  targets: [
    .target(
      name: "TarwinProbe",
      dependencies: [.product(name: "TarwinSyscall", package: "tarwin-syscall")]),
    .target(
      name: "TarwinProbeSecurity",
      dependencies: [
        "TarwinProbe",
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ]),
    .testTarget(
      name: "TarwinProbeTests", dependencies: ["TarwinProbe", "TarwinProbeSecurity"],
      path: "tests/TarwinProbeTests"),
  ]
)
