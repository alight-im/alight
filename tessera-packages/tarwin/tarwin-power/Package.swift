// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinPower",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinPower", targets: ["TarwinPower"]),
    .library(name: "TarwinPowerCalls", targets: ["TarwinPowerCalls"]),
  ],
  dependencies: [
    .package(path: "../tarwin-sched"),
    .package(path: "../tarwin-time"),
    .package(path: "../tarwin-syscall"),
    .package(name: "TarwinProviders", path: "../tarwin-syscall/providers"),
    .package(path: "../tarwin-trace"),
  ],
  targets: [
    .target(
      name: "TarwinPower",
      dependencies: [
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinTime", package: "tarwin-time"),
      ]),
    .target(
      name: "TarwinPowerCalls",
      dependencies: [
        "TarwinPower",
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
      ]),
    .testTarget(
      name: "TarwinPowerCallsTests",
      dependencies: [
        "TarwinPower", "TarwinPowerCalls",
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
      ],
      path: "tests/TarwinPowerCallsTests"),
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
