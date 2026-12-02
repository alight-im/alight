// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TvGpuGuest",
  platforms: [.macOS(.v13)],
  products: [
    .library(name: "TvGpuGuest", targets: ["TvGpuGuest"]),
    .library(name: "MosaicMetal", targets: ["MosaicMetal"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-gpu"),
    .package(path: "../../tarwin-object"),
  ],
  targets: [
    .target(name: "TvGpuGuest", dependencies: []),
    .target(name: "MosaicMetal", dependencies: ["TvGpuGuest"]),
    .testTarget(name: "MosaicMetalTests", dependencies: ["MosaicMetal", "TvGpuGuest"]),
    .testTarget(
      name: "TvGpuGuestTests",
      dependencies: [
        "TvGpuGuest",
        .product(name: "TarwinGPU", package: "tarwin-gpu"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ]),
  ]
)
