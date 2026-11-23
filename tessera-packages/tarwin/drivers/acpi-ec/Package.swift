// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "EmbeddedController", platforms: [.macOS(.v26)],
  products: [
    .library(name: "EmbeddedController", targets: ["EmbeddedController"]),
    .library(name: "EmbeddedControllerFirmware", targets: ["EmbeddedControllerFirmware"]),
    .library(name: "EmbeddedControllerSimulation", targets: ["EmbeddedControllerSimulation"]),
  ],
  dependencies: [.package(path: "../../tarwin-device"), .package(path: "../platform")],
  targets: [
    .target(
      name: "EmbeddedController",
      dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .target(
      name: "EmbeddedControllerFirmware",
      dependencies: [
        "EmbeddedController", .product(name: "PlatformDevices", package: "platform"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .target(
      name: "EmbeddedControllerSimulation",
      dependencies: [
        "EmbeddedController", .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .testTarget(
      name: "EmbeddedControllerTests",
      dependencies: [
        "EmbeddedController", "EmbeddedControllerFirmware", "EmbeddedControllerSimulation",
        .product(name: "PlatformDevices", package: "platform"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ], path: "tests/EmbeddedControllerTests"),
  ])
