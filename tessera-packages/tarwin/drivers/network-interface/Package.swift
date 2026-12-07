// swift-tools-version: 6.2
import PackageDescription

// The network-interface family is bus-independent DeviceKit surface. It
// lives outside usb-net so Ethernet, Wi-Fi, USB and virtual network drivers
// share the contract without depending on one bus binding or its hardware
// stack.
let package = Package(
  name: "NetworkInterface", platforms: [.macOS(.v26)],
  products: [.library(name: "NetworkInterface", targets: ["NetworkInterface"])],
  dependencies: [.package(path: "../../tarwin-device")],
  targets: [
    .target(
      name: "NetworkInterface",
      dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .testTarget(
      name: "NetworkInterfaceTests",
      dependencies: ["NetworkInterface"],
      path: "tests/NetworkInterfaceTests"),
  ])
