// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "UsbCcid", platforms: [.macOS(.v26)],
  products: [
    .library(name: "UsbCcid", targets: ["UsbCcid"]),
    .library(name: "UsbCcidSimulation", targets: ["UsbCcidSimulation"]),
    .library(name: "SmartCardDevice", targets: ["SmartCardDevice"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../../tarwin-ipc"),
    .package(path: "../usb"),
  ],
  targets: [
    .target(
      name: "SmartCardDevice",
      dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .target(
      name: "UsbCcid",
      dependencies: [
        "SmartCardDevice",
        .product(name: "UsbHost", package: "usb"),
        .product(name: "UsbDeviceRing", package: "usb"),
        .product(name: "UsbHostDriver", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .target(
      name: "UsbCcidSimulation",
      dependencies: [
        .product(name: "UsbSimulation", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .testTarget(
      name: "UsbCcidTests",
      dependencies: [
        "UsbCcid", "UsbCcidSimulation", "SmartCardDevice",
        .product(name: "UsbHostDriver", package: "usb"),
        .product(name: "UsbHost", package: "usb"),
        .product(name: "UsbDeviceRing", package: "usb"),
        .product(name: "UsbSimulation", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], path: "tests/UsbCcidTests"),
  ])
