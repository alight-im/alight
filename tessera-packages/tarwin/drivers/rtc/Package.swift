// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "RealTimeClockDriver", platforms: [.macOS(.v26)],
  products: [
    .library(name: "RealTimeClockDriver", targets: ["RealTimeClockDriver"]),
    .library(name: "RTCSimulation", targets: ["RTCSimulation"]),
    .library(name: "NativeRealTimeClock", targets: ["NativeRealTimeClock"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-device"), .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-syscall"),
    .package(name: "LibTesseraTarwin", path: "../../../libtessera/app/Backend/Tarwin"),
    .package(name: "NativeDriverKit", path: "../../../devicekit"),
  ],
  targets: [
    .target(
      name: "RealTimeClockDriver",
      dependencies: [.product(name: "TarwinDeviceKit", package: "tarwin-device")]),
    .target(
      name: "RTCSimulation",
      dependencies: [
        "RealTimeClockDriver", .product(name: "TarwinDeviceKit", package: "tarwin-device")
      ]),
    .target(
      name: "NativeRealTimeClock",
      dependencies: [
        "RealTimeClockDriver", .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
        .product(name: "NativeDriverKit", package: "NativeDriverKit"),
      ]),
    .testTarget(
      name: "RealTimeClockDriverTests", dependencies: ["RealTimeClockDriver", "RTCSimulation"],
      path: "tests/RealTimeClockDriverTests"),
    .testTarget(
      name: "NativeRealTimeClockTests",
      dependencies: [
        "NativeRealTimeClock", .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
        .product(name: "NativeDriverKit", package: "NativeDriverKit"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
      ],
      path: "tests/NativeRealTimeClockTests"),
  ])
