// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "GPIO", platforms: [.macOS(.v26)],
  products: [
    .library(name: "GPIOBus", targets: ["GPIOBus"]),
    .library(name: "PL061GPIO", targets: ["PL061GPIO"]),
    .library(name: "PL061Simulation", targets: ["PL061Simulation"]),
  ],
  dependencies: [.package(path: "../../tarwin-device")],
  targets: [
    .target(
      name: "GPIOBus", dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .target(
      name: "PL061GPIO",
      dependencies: ["GPIOBus", .product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .target(
      name: "PL061Simulation",
      dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .testTarget(
      name: "PL061GPIOTests",
      dependencies: [
        "GPIOBus", "PL061GPIO", "PL061Simulation",
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ], path: "tests/PL061GPIOTests"),
  ])
