// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "PS2Input", platforms: [.macOS(.v26)],
  products: [.library(name: "PS2Input", targets: ["PS2Input"])],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../../tarwin-ipc"),
    .package(path: "../input"),
  ],
  targets: [
    .target(
      name: "PS2Input",
      dependencies: [
        .product(name: "HIDInput", package: "input"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .testTarget(
      name: "PS2InputTests",
      dependencies: [
        "PS2Input", .product(name: "HIDInput", package: "input"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], path: "tests/PS2InputTests"),
  ])
