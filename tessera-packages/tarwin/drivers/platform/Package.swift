// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "PlatformDevices", platforms: [.macOS(.v26)],
  products: [
    .library(name: "PlatformDevices", targets: ["PlatformDevices"]),
    .library(name: "PlatformClocks", targets: ["PlatformClocks"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../rtc"), .package(path: "../../kcore"),
  ],
  targets: [
    .target(
      name: "PlatformDevices",
      dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .target(
      name: "PlatformClocks",
      dependencies: [
        "PlatformDevices", .product(name: "RealTimeClockDriver", package: "rtc"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    .testTarget(
      name: "PlatformDevicesTests",
      dependencies: [
        "PlatformDevices", "PlatformClocks", .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "RealTimeClockDriver", package: "rtc"),
        // The kernel's own enumeration, for parity with this package's.
        .product(name: "TarwinFirmware", package: "tarwin-device"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "KCore", package: "kcore"),
      ],
      path: "tests/PlatformDevicesTests"),
  ])
