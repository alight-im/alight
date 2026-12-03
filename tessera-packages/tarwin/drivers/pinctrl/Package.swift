// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "Pinctrl", platforms: [.macOS(.v26)],
  products: [
    .library(name: "PinctrlSingle", targets: ["PinctrlSingle"]),
    .library(name: "PinctrlSingleSimulation", targets: ["PinctrlSingleSimulation"]),
  ],
  dependencies: [.package(path: "../../tarwin-device"), .package(path: "../scmi")],
  targets: [
    .target(
      name: "PinctrlSingle",
      dependencies: [
        .product(name: "PlatformServices", package: "scmi"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .target(
      name: "PinctrlSingleSimulation",
      dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .testTarget(
      name: "PinctrlSingleTests",
      dependencies: [
        "PinctrlSingle", "PinctrlSingleSimulation",
        .product(name: "PlatformServices", package: "scmi"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ], path: "tests/PinctrlSingleTests"),
  ])
