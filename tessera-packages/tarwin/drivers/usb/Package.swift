// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "UsbHost", platforms: [.macOS(.v26)],
  products: [
    .library(name: "UsbHost", targets: ["UsbHost"]),
    .library(name: "UsbHID", targets: ["UsbHID"]),
    .library(name: "UsbDeviceRing", targets: ["UsbDeviceRing"]),
    .library(name: "UsbHostDriver", targets: ["UsbHostDriver"]),
    .library(name: "UsbSimulation", targets: ["UsbSimulation"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../../tarwin-ipc"),
    .package(path: "../input"), .package(path: "../hid-sensors"),
  ],
  targets: [
    .target(
      name: "UsbHost",
      dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .target(
      name: "UsbHID",
      dependencies: [
        "UsbHost", .product(name: "HIDInput", package: "input"),
        .product(name: "HIDSensors", package: "hid-sensors"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .target(
      name: "UsbDeviceRing",
      dependencies: [
        "UsbHost", .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .target(
      name: "UsbHostDriver",
      dependencies: [
        "UsbHost", "UsbHID", "UsbDeviceRing", .product(name: "HIDInput", package: "input"),
        .product(name: "HIDSensors", package: "hid-sensors"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .target(
      name: "UsbSimulation",
      dependencies: ["UsbHost", .product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .testTarget(
      name: "UsbHostTests",
      dependencies: [
        "UsbHost", "UsbHID", "UsbDeviceRing", "UsbHostDriver", "UsbSimulation",
        .product(name: "HIDInput", package: "input"),
        .product(name: "HIDSensors", package: "hid-sensors"),
        .product(name: "HIDSensorsSimulation", package: "hid-sensors"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], path: "tests/UsbHostTests"),
  ])
