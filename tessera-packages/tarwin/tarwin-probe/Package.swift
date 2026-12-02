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
      dependencies: [
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      ]),
    .target(
      name: "TarwinProbeSecurity",
      dependencies: [
        "TarwinProbe",
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ]),
    .testTarget(
      name: "TarwinProbeTests",
      dependencies: [
        "TarwinProbe", "TarwinProbeSecurity",
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ],
      path: "tests/TarwinProbeTests"),
  ]
)
