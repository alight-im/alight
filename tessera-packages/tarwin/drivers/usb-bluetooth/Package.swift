// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "UsbBluetooth", platforms: [.macOS(.v26)],
  products: [
    .library(name: "UsbBluetooth", targets: ["UsbBluetooth"]),
    .library(name: "UsbBluetoothSimulation", targets: ["UsbBluetoothSimulation"]),
    .library(name: "BluetoothTransport", targets: ["BluetoothTransport"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../../tarwin-ipc"),
    .package(path: "../usb"),
  ],
  targets: [
    .target(
      name: "BluetoothTransport",
      dependencies: [
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .target(
      name: "UsbBluetooth",
      dependencies: [
        "BluetoothTransport",
        .product(name: "UsbHost", package: "usb"),
        .product(name: "UsbDeviceRing", package: "usb"),
        .product(name: "UsbHostDriver", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .target(
      name: "UsbBluetoothSimulation",
      dependencies: [
        .product(name: "UsbSimulation", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .testTarget(
      name: "UsbBluetoothTests",
      dependencies: [
        "UsbBluetooth", "UsbBluetoothSimulation", "BluetoothTransport",
        .product(name: "UsbHostDriver", package: "usb"),
        .product(name: "UsbHost", package: "usb"),
        .product(name: "UsbDeviceRing", package: "usb"),
        .product(name: "UsbSimulation", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], path: "tests/UsbBluetoothTests"),
  ])
