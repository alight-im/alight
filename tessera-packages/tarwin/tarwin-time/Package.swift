// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinTime",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinTime", targets: ["TarwinTime"])],
  dependencies: [],
  targets: [
    .target(
      name: "TarwinTime", dependencies: [],
      // Section 8.1 rule 1: every unsafe construct is written `unsafe`, so
      // `tests/check-kernel-profile.sh` can hold each to its invariant
      // comment (TARWIN-K0003).
      swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinTimeTests", dependencies: ["TarwinTime"], path: "tests/TarwinTimeTests"),
  ]
)
