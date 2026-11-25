// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "UsbDfu", platforms: [.macOS(.v26)],
  products: [
    .library(name: "UsbDfu", targets: ["UsbDfu"]),
    .library(name: "UsbDfuSimulation", targets: ["UsbDfuSimulation"]),
    .library(name: "FirmwareUpdateDevice", targets: ["FirmwareUpdateDevice"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../../tarwin-ipc"),
    .package(path: "../usb"),
  ],
  targets: [
    .target(
      name: "FirmwareUpdateDevice",
      dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .target(
      name: "UsbDfu",
      dependencies: [
        "FirmwareUpdateDevice",
        .product(name: "UsbHost", package: "usb"),
        .product(name: "UsbDeviceRing", package: "usb"),
        .product(name: "UsbHostDriver", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .target(
      name: "UsbDfuSimulation",
      dependencies: [
        .product(name: "UsbSimulation", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .testTarget(
      name: "UsbDfuTests",
      dependencies: [
        "UsbDfu", "UsbDfuSimulation", "FirmwareUpdateDevice",
        .product(name: "UsbHostDriver", package: "usb"),
        .product(name: "UsbHost", package: "usb"),
        .product(name: "UsbDeviceRing", package: "usb"),
        .product(name: "UsbSimulation", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], path: "tests/UsbDfuTests"),
  ])
