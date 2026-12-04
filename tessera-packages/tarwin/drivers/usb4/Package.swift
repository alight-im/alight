// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "Usb4", platforms: [.macOS(.v26)],
  products: [
    .library(name: "Usb4", targets: ["Usb4"]),
    .library(name: "Usb4Simulation", targets: ["Usb4Simulation"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../usb"),
  ],
  targets: [
    .target(
      name: "Usb4",
      dependencies: [
        .product(name: "UsbHost", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .target(
      name: "Usb4Simulation",
      dependencies: [
        "Usb4", .product(name: "UsbHost", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .testTarget(
      name: "Usb4Tests",
      dependencies: [
        "Usb4", "Usb4Simulation", .product(name: "UsbHost", package: "usb"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ], path: "tests/Usb4Tests"),
  ]
)
