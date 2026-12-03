// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "SCMI", platforms: [.macOS(.v26)],
  products: [
    .library(name: "PlatformServices", targets: ["PlatformServices"]),
    .library(name: "SCMI", targets: ["SCMI"]),
    .library(name: "SCMISimulation", targets: ["SCMISimulation"]),
  ],
  dependencies: [.package(path: "../../tarwin-device")],
  targets: [
    .target(
      name: "PlatformServices",
      dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .target(
      name: "SCMI",
      dependencies: [
        "PlatformServices", .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .target(
      name: "SCMISimulation",
      dependencies: [
        "PlatformServices", "SCMI", .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .testTarget(
      name: "SCMITests",
      dependencies: [
        "PlatformServices", "SCMI", "SCMISimulation",
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ], path: "tests/SCMITests"),
  ])
