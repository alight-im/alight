// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "PlatformDevices", platforms: [.macOS(.v26)],
  products: [.library(name: "PlatformDevices", targets: ["PlatformDevices"])],
  dependencies: [.package(path: "../../tarwin-device"), .package(path: "../rtc")],
  targets: [
    .target(
      name: "PlatformDevices",
      dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .testTarget(
      name: "PlatformDevicesTests",
      dependencies: [
        "PlatformDevices", .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "RealTimeClockDriver", package: "rtc"),
      ],
      path: "tests/PlatformDevicesTests"),
  ])
