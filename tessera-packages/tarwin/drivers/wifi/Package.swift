// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "WiFiDriver", platforms: [.macOS(.v26)],
  products: [.library(name: "WiFiDriver", targets: ["WiFiDriver"])],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../../tarwin-ipc"),
    .package(path: "../../tarwin-net"), .package(path: "../network-interface"),
  ],
  targets: [
    .target(
      name: "WiFiDriver",
      dependencies: [
        .product(name: "NetworkInterface", package: "network-interface"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinNetWire", package: "tarwin-net"),
      ]),
    .testTarget(
      name: "WiFiDriverTests", dependencies: ["WiFiDriver"], path: "tests/WiFiDriverTests"),
  ])
