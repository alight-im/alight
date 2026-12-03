// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinArchX64",
  platforms: [.macOS(.v13)],
  products: [
    .library(name: "TarwinArchX64", targets: ["TarwinArchX64"]),
    .executable(name: "tarwin-stack-depth-x64", targets: ["tarwin-stack-depth-x64"]),
  ],
  dependencies: [.package(path: "../kcore")],
  targets: [
    .target(name: "TarwinArchX64Asm", dependencies: []),
    .target(
      name: "TarwinArchX64",
      dependencies: [
        .product(name: "KCore", package: "kcore"),
        .targetItem(name: "TarwinArchX64Asm", condition: nil),
      ],
      // Section 8.1 rule 1: every unsafe construct is written `unsafe`, so
      // `tests/check-kernel-profile.sh` can hold each to its invariant comment
      // (TARWIN-K0003).
      swiftSettings: [.strictMemorySafety()]),
    // Hosted build tool for the section 8.3 stack-depth check (TARWIN-K0002).
    .target(
      name: "TarwinStackDepthX64",
      dependencies: [.product(name: "KCore", package: "kcore")]),
    .executableTarget(
      name: "tarwin-stack-depth-x64", dependencies: ["TarwinStackDepthX64"]),
    .testTarget(
      name: "TarwinArchX64Tests", dependencies: ["TarwinArchX64", "TarwinStackDepthX64"],
      path: "tests/TarwinArchX64Tests"),
  ]
)
