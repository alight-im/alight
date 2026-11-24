// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "UsbAudio", platforms: [.macOS(.v26)],
  products: [
    .library(name: "UsbAudio", targets: ["UsbAudio"]),
    .library(name: "UsbAudioSimulation", targets: ["UsbAudioSimulation"]),
    .library(name: "AudioDevice", targets: ["AudioDevice"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../../tarwin-ipc"),
    .package(path: "../usb"),
  ],
  targets: [
    .target(
      name: "AudioDevice",
      dependencies: [
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .target(
      name: "UsbAudio",
      dependencies: [
        "AudioDevice",
        .product(name: "UsbHost", package: "usb"),
        .product(name: "UsbDeviceRing", package: "usb"),
        .product(name: "UsbHostDriver", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .target(
      name: "UsbAudioSimulation",
      dependencies: [
        .product(name: "UsbSimulation", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .testTarget(
      name: "UsbAudioTests",
      dependencies: [
        "UsbAudio", "UsbAudioSimulation", "AudioDevice",
        .product(name: "UsbHost", package: "usb"),
        .product(name: "UsbHostDriver", package: "usb"),
        .product(name: "UsbDeviceRing", package: "usb"),
        .product(name: "UsbSimulation", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], path: "tests/UsbAudioTests"),
  ])
