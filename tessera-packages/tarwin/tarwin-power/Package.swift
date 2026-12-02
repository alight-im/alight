// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinPower",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinPower", targets: ["TarwinPower"])],
  dependencies: [
    .package(path: "../tarwin-sched"),
    .package(path: "../tarwin-time"),
  ],
  targets: [
    .target(
      name: "TarwinPower",
      dependencies: [
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinTime", package: "tarwin-time"),
      ]),
    .testTarget(
      name: "TarwinPowerTests",
      dependencies: [
        "TarwinPower",
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinTime", package: "tarwin-time"),
      ],
      path: "tests/TarwinPowerTests"),
  ]
)
