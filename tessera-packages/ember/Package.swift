// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Ember",
  platforms: [.macOS(.v13)],
  products: [
    .library(name: "Ember", targets: ["Ember"]),
    .library(name: "EmberTvGpu", targets: ["EmberTvGpu"]),
  ],
  dependencies: [
    .package(path: "../tarwin/drivers/tvgpu"),
    .package(path: "../tarwin/tarwin-gpu"),
  ],
  targets: [
    .target(name: "Ember", dependencies: []),
    .target(
      name: "EmberTvGpu",
      dependencies: ["Ember", .product(name: "TvGpuGuest", package: "tvgpu")]),
    .testTarget(
      name: "EmberTests",
      dependencies: [
        "Ember", "EmberTvGpu",
        .product(name: "TvGpuGuest", package: "tvgpu"),
        .product(name: "TarwinGPU", package: "tarwin-gpu"),
      ]),
  ]
)
