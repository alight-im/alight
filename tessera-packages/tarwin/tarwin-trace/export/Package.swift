// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "PerfettoExport",
  platforms: [.macOS("26.0")],
  products: [.library(name: "PerfettoExport", targets: ["PerfettoExport"])],
  dependencies: [
    .package(path: ".."),
    .package(path: "../../tarwin-object"),
  ],
  targets: [
    .target(
      name: "PerfettoExport",
      dependencies: [
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ]
    ),
    .testTarget(
      name: "PerfettoExportTests",
      dependencies: [
        "PerfettoExport",
        .product(name: "TarwinObject", package: "tarwin-object"),
      ],
      path: "tests/PerfettoExportTests"),
  ]
)
