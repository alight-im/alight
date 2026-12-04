// swift-tools-version: 6.0
import PackageDescription

// The Tarwin side of KMetal's driver contract (Tarwin.md section 22,
// decision GP-062): what a KMetal hardware family's Tarwin kernel adapter is
// written against. Nothing here imports a Kios framework.
let package = Package(
  name: "TarwinKMetal",
  platforms: [.macOS(.v13)],
  products: [
    .library(name: "TarwinKMetal", targets: ["TarwinKMetal"]),
    .library(name: "TarwinKMetalTvGpu", targets: ["TarwinKMetalTvGpu"]),
  ],
  dependencies: [
    .package(path: "../../drivers/tvgpu"),
    .package(path: ".."),
  ],
  targets: [
    .target(name: "TarwinKMetal", dependencies: []),
    .target(
      name: "TarwinKMetalTvGpu",
      dependencies: ["TarwinKMetal", .product(name: "TvGpuGuest", package: "tvgpu")]),
    .testTarget(
      name: "TarwinKMetalTests",
      dependencies: [
        "TarwinKMetal", "TarwinKMetalTvGpu",
        .product(name: "TvGpuGuest", package: "tvgpu"),
        .product(name: "TarwinGPU", package: "tarwin-gpu"),
      ]),
  ]
)
