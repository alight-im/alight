// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "I2CHID", platforms: [.macOS(.v26)],
  products: [
    .library(name: "I2CBus", targets: ["I2CBus"]),
    .library(name: "I2CHID", targets: ["I2CHID"]),
    .library(name: "I2CHIDSimulation", targets: ["I2CHIDSimulation"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../../tarwin-ipc"),
    .package(path: "../input"), .package(path: "../gpio"),
    .package(path: "../hid-sensors"),
  ],
  targets: [
    .target(
      name: "I2CBus",
      dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .target(
      name: "I2CHID",
      dependencies: [
        "I2CBus", .product(name: "HIDInput", package: "input"),
        .product(name: "HIDSensors", package: "hid-sensors"),
        .product(name: "GPIOBus", package: "gpio"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .target(
      name: "I2CHIDSimulation",
      dependencies: ["I2CBus", .product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .testTarget(
      name: "I2CHIDTests",
      dependencies: [
        "I2CBus", "I2CHID", "I2CHIDSimulation", .product(name: "HIDInput", package: "input"),
        .product(name: "HIDSensors", package: "hid-sensors"),
        .product(name: "HIDSensorsSimulation", package: "hid-sensors"),
        .product(name: "GPIOBus", package: "gpio"), .product(name: "PL061GPIO", package: "gpio"),
        .product(name: "PL061Simulation", package: "gpio"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], path: "tests/I2CHIDTests"),
  ])
