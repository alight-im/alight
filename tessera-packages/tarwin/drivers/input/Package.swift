// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "HIDInput", platforms: [.macOS(.v26)],
  products: [.library(name: "HIDInput", targets: ["HIDInput"])],
  dependencies: [.package(path: "../../tarwin-device"), .package(path: "../../tarwin-ipc")],
  targets: [
    .target(
      name: "HIDInput",
      dependencies: [
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .testTarget(
      name: "HIDInputTests", dependencies: ["HIDInput"], path: "tests/HIDInputTests"),
  ])
