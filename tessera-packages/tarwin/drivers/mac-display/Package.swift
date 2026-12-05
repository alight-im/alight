// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "MacDisplay",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "MacDisplay", targets: ["MacDisplay"]),
    .executable(name: "mac-display-demo", targets: ["MacDisplayDemo"]),
  ],
  dependencies: [
    .package(path: "../mac-hid"),
    .package(path: "../mac-power"),
    .package(path: "../metal-gpu"),
    .package(path: "../tvgpu"),
    .package(path: "../../tarwin-gpu"),
  ],
  targets: [
    .target(
      name: "MacDisplay",
      dependencies: [
        .product(name: "HostedDeviceWire", package: "mac-hid"),
        .product(name: "HostedMetalGPU", package: "metal-gpu"),
        .product(name: "MacHIDCapture", package: "mac-hid"),
        .product(name: "MacPowerHost", package: "mac-power"),
      ]),
    .executableTarget(
      name: "MacDisplayDemo",
      dependencies: [
        "MacDisplay", .product(name: "HostedMetalGPU", package: "metal-gpu"),
        .product(name: "TvGpuGuest", package: "tvgpu"),
        .product(name: "TarwinGPU", package: "tarwin-gpu"),
      ]),
    .testTarget(
      name: "MacDisplayTests",
      dependencies: [
        "MacDisplay", .product(name: "HostedMetalGPU", package: "metal-gpu"),
        .product(name: "HostedDeviceWire", package: "mac-hid"),
        .product(name: "MacHIDCapture", package: "mac-hid"),
        .product(name: "MacHIDDriver", package: "mac-hid"),
        .product(name: "TvGpuGuest", package: "tvgpu"),
        .product(name: "TarwinGPU", package: "tarwin-gpu"),
      ]),
  ]
)
