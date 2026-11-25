// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "RealTimeClockDriver", platforms: [.macOS(.v26)],
  products: [
    .library(name: "RealTimeClockDriver", targets: ["RealTimeClockDriver"]),
    .library(name: "RTCSimulation", targets: ["RTCSimulation"]),
  ],
  dependencies: [.package(path: "../../tarwin-device")],
  targets: [
    .target(
      name: "RealTimeClockDriver",
      dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .target(
      name: "RTCSimulation",
      dependencies: [
        "RealTimeClockDriver", .product(name: "TarwinDeviceKit", package: "tarwin-device")
      ]),
    .testTarget(
      name: "RealTimeClockDriverTests", dependencies: ["RealTimeClockDriver", "RTCSimulation"],
      path: "tests/RealTimeClockDriverTests"),
  ])
