// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "USBMassStorage", platforms: [.macOS(.v26)],
  products: [
    .library(name: "USBMassStorage", targets: ["USBMassStorage"]),
    .library(name: "PolledUSBStorage", targets: ["PolledUSBStorage"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-block"), .package(path: "../../tarwin-ipc"),
    .package(path: "../../tarwin-device"),
    .package(path: "../usb"),
  ],
  targets: [
    .target(name: "PolledUSBStorage", dependencies: []),
    .target(
      name: "USBMassStorage",
      dependencies: [
        .product(name: "TarwinBlockWire", package: "tarwin-block"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "UsbHost", package: "usb"),
        .product(name: "UsbDeviceRing", package: "usb"),
        .product(name: "UsbHostDriver", package: "usb"),
      ]),
    .testTarget(
      name: "USBMassStorageTests",
      dependencies: [
        "USBMassStorage", "PolledUSBStorage",
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinIoCompletion", package: "tarwin-device"),
        .product(name: "TarwinBlock", package: "tarwin-block"),
        .product(name: "UsbHost", package: "usb"),
        .product(name: "UsbDeviceRing", package: "usb"),
        .product(name: "UsbHostDriver", package: "usb"),
        .product(name: "UsbSimulation", package: "usb"),
      ]),
  ]
)
