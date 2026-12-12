// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "PCA9555", platforms: [.macOS(.v26)],
  products: [
    .library(name: "PCA9555GPIO", targets: ["PCA9555GPIO"]),
    .library(name: "PCA9555Simulation", targets: ["PCA9555Simulation"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../gpio"),
    .package(path: "../i2c-hid"),
  ],
  targets: [
    .target(
      name: "PCA9555GPIO",
      dependencies: [
        .product(name: "GPIOBus", package: "gpio"),
        .product(name: "I2CBus", package: "i2c-hid"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .target(
      name: "PCA9555Simulation",
      dependencies: [
        "PCA9555GPIO",
        .product(name: "I2CBus", package: "i2c-hid"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .testTarget(
      name: "PCA9555GPIOTests",
      dependencies: [
        "PCA9555GPIO", "PCA9555Simulation",
        .product(name: "GPIOBus", package: "gpio"),
        .product(name: "I2CBus", package: "i2c-hid"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ], path: "tests/PCA9555GPIOTests"),
  ])
