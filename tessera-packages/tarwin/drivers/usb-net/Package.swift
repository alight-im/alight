// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "UsbNetwork", platforms: [.macOS(.v26)],
  products: [
    .library(name: "UsbNetwork", targets: ["UsbNetwork"]),
    .library(name: "UsbNetworkSimulation", targets: ["UsbNetworkSimulation"]),
    .library(name: "NetworkInterface", targets: ["NetworkInterface"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../../tarwin-ipc"),
    .package(path: "../../tarwin-net"), .package(path: "../usb"),
  ],
  targets: [
    .target(
      name: "NetworkInterface",
      dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .target(
      name: "UsbNetwork",
      dependencies: [
        "NetworkInterface",
        .product(name: "UsbHost", package: "usb"),
        .product(name: "UsbDeviceRing", package: "usb"),
        .product(name: "UsbHostDriver", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinNetWire", package: "tarwin-net"),
      ]),
    .target(
      name: "UsbNetworkSimulation",
      dependencies: [
        .product(name: "UsbSimulation", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .testTarget(
      name: "UsbNetworkTests",
      dependencies: [
        "UsbNetwork", "UsbNetworkSimulation", "NetworkInterface",
        .product(name: "UsbHostDriver", package: "usb"),
        .product(name: "UsbHost", package: "usb"),
        .product(name: "UsbDeviceRing", package: "usb"),
        .product(name: "UsbSimulation", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinNetWire", package: "tarwin-net"),
      ], path: "tests/UsbNetworkTests"),
  ])
