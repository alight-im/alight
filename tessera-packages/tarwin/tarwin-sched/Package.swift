// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinSched", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinSched", targets: ["TarwinSched"])],
  dependencies: [.package(path: "../tarwin-time")],
  targets: [
    .target(
      name: "TarwinSched", dependencies: [.product(name: "TarwinTime", package: "tarwin-time")],
      // Section 8.1 rule 1: every unsafe construct is written `unsafe`, so
      // `tests/check-kernel-profile.sh` can hold each to its invariant
      // comment (TARWIN-K0003).
      swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinSchedTests", dependencies: ["TarwinSched"], path: "tests/TarwinSchedTests"),
  ])
