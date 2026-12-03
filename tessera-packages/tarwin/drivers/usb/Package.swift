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
    .library(name: "NativeUsbHost", targets: ["NativeUsbHost"]),
    .library(name: "UsbDebug", targets: ["UsbDebug"]),
    .library(name: "UsbDebugSimulation", targets: ["UsbDebugSimulation"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../../tarwin-ipc"),
    .package(path: "../../tarwin-object"), .package(path: "../../tarwin-syscall"),
    .package(path: "../../libtessera"),
    .package(name: "LibTesseraTarwin", path: "../../../libtessera/app/Backend/Tarwin"),
    .package(name: "NativeDriverKit", path: "../../../devicekit"),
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
    .target(
      name: "NativeUsbHost",
      dependencies: [
        "UsbHost", "UsbHostDriver",
        .product(name: "HIDInput", package: "input"),
        .product(name: "HIDSensors", package: "hid-sensors"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "LibTesseraNative", package: "libtessera"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
        .product(name: "NativeDriverKit", package: "NativeDriverKit"),
      ]),
    .target(name: "UsbDebug", dependencies: []),
    .target(name: "UsbDebugSimulation", dependencies: ["UsbDebug"]),
    .testTarget(
      name: "UsbDebugTests",
      dependencies: ["UsbDebug", "UsbDebugSimulation"], path: "tests/UsbDebugTests"),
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
    .testTarget(
      name: "NativeUsbHostTests",
      dependencies: [
        "NativeUsbHost", "UsbHost", "UsbHostDriver",
        .product(name: "HIDInput", package: "input"),
        .product(name: "HIDSensors", package: "hid-sensors"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
        .product(name: "NativeDriverKit", package: "NativeDriverKit"),
      ], path: "tests/NativeUsbHostTests"),
  ])
