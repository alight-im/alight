// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "UsbPrinter", platforms: [.macOS(.v26)],
  products: [
    .library(name: "UsbPrinter", targets: ["UsbPrinter"]),
    .library(name: "UsbPrinterSimulation", targets: ["UsbPrinterSimulation"]),
    .library(name: "PrinterDevice", targets: ["PrinterDevice"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../../tarwin-ipc"),
    .package(path: "../usb"),
  ],
  targets: [
    .target(
      name: "PrinterDevice",
      dependencies: [
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .target(
      name: "UsbPrinter",
      dependencies: [
        "PrinterDevice",
        .product(name: "UsbHost", package: "usb"),
        .product(name: "UsbDeviceRing", package: "usb"),
        .product(name: "UsbHostDriver", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .target(
      name: "UsbPrinterSimulation",
      dependencies: [
        .product(name: "UsbSimulation", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .testTarget(
      name: "UsbPrinterTests",
      dependencies: [
        "UsbPrinter", "UsbPrinterSimulation", "PrinterDevice",
        .product(name: "UsbHostDriver", package: "usb"),
        .product(name: "UsbHost", package: "usb"),
        .product(name: "UsbDeviceRing", package: "usb"),
        .product(name: "UsbSimulation", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], path: "tests/UsbPrinterTests"),
  ])
