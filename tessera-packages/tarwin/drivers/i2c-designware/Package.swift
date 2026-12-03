// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "DesignWareI2C", platforms: [.macOS(.v26)],
  products: [
    .library(name: "DesignWareI2C", targets: ["DesignWareI2C"]),
    .library(name: "DesignWareI2CSimulation", targets: ["DesignWareI2CSimulation"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../../tarwin-ipc"),
    .package(path: "../i2c-hid"), .package(path: "../input"),
  ],
  targets: [
    .target(
      name: "DesignWareI2C",
      dependencies: [
        .product(name: "I2CBus", package: "i2c-hid"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .target(
      name: "DesignWareI2CSimulation",
      dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .testTarget(
      name: "DesignWareI2CTests",
      dependencies: [
        "DesignWareI2C", "DesignWareI2CSimulation",
        .product(name: "I2CBus", package: "i2c-hid"),
        .product(name: "I2CHID", package: "i2c-hid"),
        .product(name: "I2CHIDSimulation", package: "i2c-hid"),
        .product(name: "HIDInput", package: "input"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], path: "tests/DesignWareI2CTests"),
  ])
