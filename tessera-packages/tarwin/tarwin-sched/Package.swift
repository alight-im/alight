// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinSched", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinSched", targets: ["TarwinSched"])],
  dependencies: [
    .package(path: "../tarwin-time"),
    // Tests only: the accounted interrupt mask is tried under kcore's spin
    // locks. The scheduler itself does not import kcore.
    .package(path: "../kcore"),
  ],
  targets: [
    .target(
      name: "TarwinSched", dependencies: [.product(name: "TarwinTime", package: "tarwin-time")],
      // Section 8.1 rule 1: every unsafe construct is written `unsafe`, so
      // `tests/check-kernel-profile.sh` can hold each to its invariant
      // comment (TARWIN-K0003).
      // RawLayout: the run queue is initialized and borrowed in place
      // (TS-107).
      swiftSettings: [.strictMemorySafety(), .enableExperimentalFeature("RawLayout")]),
    .testTarget(
      name: "TarwinSchedTests",
      dependencies: ["TarwinSched", .product(name: "KCore", package: "kcore")],
      path: "tests/TarwinSchedTests"),
  ])
