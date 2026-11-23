// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "ACPIThermalDevices", platforms: [.macOS(.v26)],
  products: [
    .library(name: "ACPIThermalDevices", targets: ["ACPIThermalDevices"]),
    .library(name: "ACPIThermalFirmware", targets: ["ACPIThermalFirmware"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../acpi-power"),
    .package(path: "../platform"),
  ],
  targets: [
    .target(
      name: "ACPIThermalDevices",
      dependencies: [
        .product(name: "ACPIPowerDevices", package: "acpi-power"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .target(
      name: "ACPIThermalFirmware",
      dependencies: [
        "ACPIThermalDevices",
        .product(name: "ACPIPowerDevices", package: "acpi-power"),
        .product(name: "ACPIPowerFirmware", package: "acpi-power"),
        .product(name: "PlatformDevices", package: "platform"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .testTarget(
      name: "ACPIThermalDevicesTests",
      dependencies: [
        "ACPIThermalDevices", "ACPIThermalFirmware",
        .product(name: "ACPIPowerDevices", package: "acpi-power"),
        .product(name: "ACPIPowerFirmware", package: "acpi-power"),
        .product(name: "PlatformDevices", package: "platform"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ], path: "tests/ACPIThermalDevicesTests"),
  ])
