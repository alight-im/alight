// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "UsbNetwork", platforms: [.macOS(.v26)],
  products: [
    .library(name: "UsbNetwork", targets: ["UsbNetwork"]),
    .library(name: "UsbNetworkSimulation", targets: ["UsbNetworkSimulation"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../../tarwin-ipc"),
    .package(path: "../../tarwin-net"), .package(path: "../network-interface"),
    .package(path: "../usb"),
  ],
  targets: [
    .target(
      name: "UsbNetwork",
      dependencies: [
        .product(name: "NetworkInterface", package: "network-interface"),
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
        "UsbNetwork", "UsbNetworkSimulation",
        .product(name: "NetworkInterface", package: "network-interface"),
        .product(name: "UsbHostDriver", package: "usb"),
        .product(name: "UsbHost", package: "usb"),
        .product(name: "UsbDeviceRing", package: "usb"),
        .product(name: "UsbSimulation", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinNetWire", package: "tarwin-net"),
      ], path: "tests/UsbNetworkTests"),
  ])
