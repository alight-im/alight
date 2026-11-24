// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "HIDSensors", platforms: [.macOS(.v26)],
  products: [
    .library(name: "HIDSensors", targets: ["HIDSensors"]),
    .library(name: "HIDSensorsSimulation", targets: ["HIDSensorsSimulation"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../../tarwin-ipc"),
    .package(path: "../input"),
  ],
  targets: [
    .target(
      name: "HIDSensors",
      dependencies: [
        .product(name: "HIDInput", package: "input"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .target(name: "HIDSensorsSimulation"),
    .testTarget(
      name: "HIDSensorsTests",
      dependencies: [
        "HIDSensors", "HIDSensorsSimulation", .product(name: "HIDInput", package: "input"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], path: "tests/HIDSensorsTests"),
  ])
