// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinBlock", platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinBlockWire", targets: ["TarwinBlockWire"]),
    .library(name: "TarwinBlockDriver", targets: ["TarwinBlockDriver"]),
    .library(name: "TarwinBlock", targets: ["TarwinBlock"]),
  ],
  dependencies: [.package(path: "../tarwin-ipc"), .package(path: "../tarwin-device")],
  targets: [
    .target(
      name: "TarwinBlockWire", dependencies: [.product(name: "TarwinIPC", package: "tarwin-ipc")]),
    .target(
      name: "TarwinBlockDriver",
      dependencies: [
        "TarwinBlockWire", .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
      ]),
    .target(
      name: "TarwinBlock",
      dependencies: [
        "TarwinBlockWire", .product(name: "TarwinIoCompletion", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
    .testTarget(
      name: "TarwinBlockTests",
      dependencies: [
        "TarwinBlock", "TarwinBlockDriver", "TarwinBlockWire",
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinIoCompletion", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], path: "tests/TarwinBlockTests"),
  ]
)
