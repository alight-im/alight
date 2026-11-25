// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "UsbTypeC", platforms: [.macOS(.v26)],
  products: [
    .library(name: "UsbTypeC", targets: ["UsbTypeC"]),
    .library(name: "UsbTypeCFirmware", targets: ["UsbTypeCFirmware"]),
    .library(name: "UsbTypeCSimulation", targets: ["UsbTypeCSimulation"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../acpi-power"),
    .package(path: "../platform"),
  ],
  targets: [
    .target(
      name: "UsbTypeC",
      dependencies: [
        .product(name: "ACPIPowerDevices", package: "acpi-power"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .target(
      name: "UsbTypeCFirmware",
      dependencies: [
        "UsbTypeC", .product(name: "PlatformDevices", package: "platform"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .target(
      name: "UsbTypeCSimulation",
      dependencies: ["UsbTypeC", .product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .testTarget(
      name: "UsbTypeCTests",
      dependencies: [
        "UsbTypeC", "UsbTypeCFirmware", "UsbTypeCSimulation",
        .product(name: "ACPIPowerDevices", package: "acpi-power"),
        .product(name: "PlatformDevices", package: "platform"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ], path: "tests/UsbTypeCTests"),
  ])
