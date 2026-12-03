// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "UsbVideo", platforms: [.macOS(.v26)],
  products: [
    .library(name: "UsbVideo", targets: ["UsbVideo"]),
    .library(name: "UsbVideoSimulation", targets: ["UsbVideoSimulation"]),
    .library(name: "CameraDevice", targets: ["CameraDevice"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../../tarwin-ipc"),
    .package(path: "../usb"),
  ],
  targets: [
    .target(
      name: "CameraDevice",
      dependencies: [
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .target(
      name: "UsbVideo",
      dependencies: [
        "CameraDevice",
        .product(name: "UsbHost", package: "usb"),
        .product(name: "UsbDeviceRing", package: "usb"),
        .product(name: "UsbHostDriver", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .target(
      name: "UsbVideoSimulation",
      dependencies: [
        .product(name: "UsbSimulation", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .testTarget(
      name: "UsbVideoTests",
      dependencies: [
        "UsbVideo", "UsbVideoSimulation", "CameraDevice",
        .product(name: "UsbHost", package: "usb"),
        .product(name: "UsbHostDriver", package: "usb"),
        .product(name: "UsbDeviceRing", package: "usb"),
        .product(name: "UsbSimulation", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], path: "tests/UsbVideoTests"),
  ])
