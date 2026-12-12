// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "PCF857x", platforms: [.macOS(.v26)],
  products: [
    .library(name: "PCF857xGPIO", targets: ["PCF857xGPIO"]),
    .library(name: "PCF857xSimulation", targets: ["PCF857xSimulation"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../gpio"),
    .package(path: "../i2c-hid"),
  ],
  targets: [
    .target(
      name: "PCF857xGPIO",
      dependencies: [
        .product(name: "GPIOBus", package: "gpio"),
        .product(name: "I2CBus", package: "i2c-hid"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .target(
      name: "PCF857xSimulation",
      dependencies: [
        "PCF857xGPIO",
        .product(name: "I2CBus", package: "i2c-hid"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .testTarget(
      name: "PCF857xGPIOTests",
      dependencies: [
        "PCF857xGPIO", "PCF857xSimulation",
        .product(name: "GPIOBus", package: "gpio"),
        .product(name: "I2CBus", package: "i2c-hid"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ], path: "tests/PCF857xGPIOTests"),
  ])
