// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "SPI", platforms: [.macOS(.v26)],
  products: [
    .library(name: "SPIBus", targets: ["SPIBus"]),
    .library(name: "PL022SPI", targets: ["PL022SPI"]),
    .library(name: "SPIGPIO", targets: ["SPIGPIO"]),
    .library(name: "PL022Simulation", targets: ["PL022Simulation"]),
  ],
  dependencies: [.package(path: "../../tarwin-device"), .package(path: "../gpio")],
  targets: [
    .target(
      name: "SPIBus", dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .target(
      name: "PL022SPI",
      dependencies: ["SPIBus", .product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .target(
      name: "SPIGPIO",
      dependencies: [
        "SPIBus", .product(name: "GPIOBus", package: "gpio"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .target(
      name: "PL022Simulation",
      dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .testTarget(
      name: "PL022SPITests",
      dependencies: [
        "SPIBus", "PL022SPI", "SPIGPIO", "PL022Simulation",
        .product(name: "GPIOBus", package: "gpio"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ], path: "tests/PL022SPITests"),
  ])
