// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinArchRv64",
  platforms: [.macOS(.v13)],
  products: [
    .library(name: "TarwinArchRv64", targets: ["TarwinArchRv64"]),
    .executable(name: "tarwin-stack-depth-rv64", targets: ["tarwin-stack-depth-rv64"]),
  ],
  dependencies: [.package(path: "../kcore")],
  targets: [
    .target(name: "TarwinArchRv64Asm", dependencies: []),
    .target(
      name: "TarwinArchRv64",
      dependencies: [
        .product(name: "KCore", package: "kcore"),
        .targetItem(name: "TarwinArchRv64Asm", condition: nil),
      ],
      // Section 8.1 rule 1: every unsafe construct is written `unsafe`, so
      // `tests/check-kernel-profile.sh` can hold each to its invariant comment
      // (TARWIN-K0003).
      swiftSettings: [.strictMemorySafety()]),
    // Hosted build tool for the section 8.3 stack-depth check (TARWIN-K0002).
    .target(
      name: "TarwinStackDepthRv64",
      dependencies: [.product(name: "KCore", package: "kcore")]),
    .executableTarget(
      name: "tarwin-stack-depth-rv64", dependencies: ["TarwinStackDepthRv64"]),
    .testTarget(
      name: "TarwinArchRv64Tests", dependencies: ["TarwinArchRv64", "TarwinStackDepthRv64"],
      path: "tests/TarwinArchRv64Tests"),
  ]
)
