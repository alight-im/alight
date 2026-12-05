// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinArchAarch64",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinArchAarch64", targets: ["TarwinArchAarch64"]),
    .executable(name: "tarwin-stack-depth-aarch64", targets: ["tarwin-stack-depth-aarch64"]),
  ],
  dependencies: [.package(path: "../kcore")],
  targets: [
    .target(name: "TarwinArchAarch64Asm", dependencies: []),
    .target(
      name: "TarwinArchAarch64",
      dependencies: [
        .product(name: "KCore", package: "kcore"),
        .targetItem(name: "TarwinArchAarch64Asm", condition: nil),
      ],
      // Section 8.1 rule 1: every unsafe construct is written `unsafe`, so
      // `tests/check-kernel-profile.sh` can hold each to its invariant
      // comment (TARWIN-K0003).
      swiftSettings: [.strictMemorySafety()]),
    // Hosted build tool for the section 8.3 stack-depth check (TARWIN-K0002).
    .target(
      name: "TarwinStackDepthAarch64",
      dependencies: [.product(name: "KCore", package: "kcore")]),
    .executableTarget(
      name: "tarwin-stack-depth-aarch64", dependencies: ["TarwinStackDepthAarch64"]),
    .testTarget(
      name: "TarwinArchAarch64Tests",
      dependencies: ["TarwinArchAarch64", "TarwinStackDepthAarch64"],
      path: "tests/TarwinArchAarch64Tests"),
  ]
)
