// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TarwinProbe",
  products: [
    .library(name: "TarwinProbe", targets: ["TarwinProbe"]),
    .library(name: "TarwinProbeSecurity", targets: ["TarwinProbeSecurity"]),
  ],
  dependencies: [
    .package(path: "../tarwin-object"),
    .package(path: "../tarwin-security"),
    .package(path: "../tarwin-syscall"),
  ],
  targets: [
    .target(
      name: "TarwinProbe",
      dependencies: [
        .product(name: "TarwinObject", package: "tarwin-object"),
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
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ],
      path: "tests/TarwinProbeTests"),
  ]
)
