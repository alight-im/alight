// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "PlatformDevices", platforms: [.macOS(.v26)],
  products: [
    .library(name: "PlatformDevices", targets: ["PlatformDevices"]),
    .library(name: "PlatformClocks", targets: ["PlatformClocks"]),
    .library(name: "PlatformBuses", targets: ["PlatformBuses"]),
    .library(name: "PlatformGPIO", targets: ["PlatformGPIO"]),
    .library(name: "PlatformI2C", targets: ["PlatformI2C"]),
    .library(name: "PlatformSPI", targets: ["PlatformSPI"]),
    .library(name: "PlatformPower", targets: ["PlatformPower"]),
    .library(name: "PlatformPins", targets: ["PlatformPins"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../rtc"), .package(path: "../../kcore"),
    .package(path: "../gpio"), .package(path: "../i2c-hid"), .package(path: "../scmi"),
    .package(path: "../spi"),
  ],
  targets: [
    .target(
      name: "PlatformDevices",
      dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .target(
      name: "PlatformGPIO",
      dependencies: [
        "PlatformDevices", .product(name: "GPIOBus", package: "gpio"),
        .product(name: "DesignWareGPIO", package: "gpio"),
        .product(name: "PlatformServices", package: "scmi"),
      ]),
    .target(
      name: "PlatformI2C",
      dependencies: ["PlatformDevices", .product(name: "I2CBus", package: "i2c-hid")]),
    .target(
      name: "PlatformSPI",
      dependencies: [
        "PlatformDevices", .product(name: "GPIOBus", package: "gpio"),
        .product(name: "SPIBus", package: "spi"), .product(name: "SPIGPIO", package: "spi"),
      ]),
    .target(
      name: "PlatformPower",
      dependencies: ["PlatformDevices"]),
    .target(
      name: "PlatformPins",
      dependencies: [
        "PlatformDevices", .product(name: "PlatformServices", package: "scmi"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .target(
      name: "PlatformClocks",
      dependencies: [
        "PlatformDevices", .product(name: "RealTimeClockDriver", package: "rtc"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .target(
      name: "PlatformBuses",
      dependencies: [
        "PlatformDevices", .product(name: "GPIOBus", package: "gpio"),
        .product(name: "I2CBus", package: "i2c-hid"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .testTarget(
      name: "PlatformDevicesTests",
      dependencies: [
        "PlatformDevices", "PlatformClocks", "PlatformBuses", "PlatformGPIO", "PlatformI2C",
        "PlatformSPI", "PlatformPower", "PlatformPins",
        .product(name: "GPIOBus", package: "gpio"), .product(name: "PL061GPIO", package: "gpio"),
        .product(name: "PL061Simulation", package: "gpio"),
        .product(name: "DesignWareGPIO", package: "gpio"),
        .product(name: "I2CBus", package: "i2c-hid"),
        .product(name: "SPIBus", package: "spi"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "PlatformServices", package: "scmi"),
        .product(name: "RealTimeClockDriver", package: "rtc"),
        // The kernel's own enumeration, for parity with this package's.
        .product(name: "TarwinFirmware", package: "tarwin-device"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "KCore", package: "kcore"),
      ],
      path: "tests/PlatformDevicesTests"),
  ])
