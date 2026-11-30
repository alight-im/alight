// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinSched", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinSched", targets: ["TarwinSched"])],
  dependencies: [.package(path: "../tarwin-time")],
  targets: [
    .target(
      name: "TarwinSched", dependencies: [.product(name: "TarwinTime", package: "tarwin-time")]),
    .testTarget(
      name: "TarwinSchedTests", dependencies: ["TarwinSched"], path: "tests/TarwinSchedTests"),
  ])
