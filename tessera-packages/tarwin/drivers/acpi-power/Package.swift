// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "ACPIPowerDevices", platforms: [.macOS(.v26)],
  products: [
    .library(name: "ACPIPowerDevices", targets: ["ACPIPowerDevices"]),
    .library(name: "ACPIPowerFirmware", targets: ["ACPIPowerFirmware"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../../tarwin-ipc"),
    .package(path: "../acpi-ec"), .package(path: "../input"), .package(path: "../platform"),
  ],
  targets: [
    .target(
      name: "ACPIPowerDevices",
      dependencies: [
        .product(name: "EmbeddedController", package: "acpi-ec"),
        .product(name: "HIDInput", package: "input"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .target(
      name: "ACPIPowerFirmware",
      dependencies: [
        "ACPIPowerDevices", .product(name: "EmbeddedController", package: "acpi-ec"),
        .product(name: "EmbeddedControllerFirmware", package: "acpi-ec"),
        .product(name: "PlatformDevices", package: "platform"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .testTarget(
      name: "ACPIPowerDevicesTests",
      dependencies: [
        "ACPIPowerDevices", "ACPIPowerFirmware",
        .product(name: "EmbeddedController", package: "acpi-ec"),
        .product(name: "EmbeddedControllerFirmware", package: "acpi-ec"),
        .product(name: "HIDInput", package: "input"),
        .product(name: "PlatformDevices", package: "platform"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], path: "tests/ACPIPowerDevicesTests"),
  ])
